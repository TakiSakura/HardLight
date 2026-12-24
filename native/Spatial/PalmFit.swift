import Foundation
import simd

/// Camera coordinates in metres, mirrored X, down Y, positive Z away.
/// normal is the visible surface normal, not a classifier for palm vs back.
struct PalmFit {
    let center, across, up, normal: SIMD3<Float>
    let quality: Float
}

private struct PalmSample {
    let basis: SIMD3<Float>
    let z, weight: Float
}

/// Fit inverse optical depth over the interior of the palm. A pinhole
/// projection makes 1/Z affine in image coordinates for any planar surface.
func fitPalm(_ hand:Hand,_ k:MetricK,_ depth:UnsafePointer<Float>,_ confidence:UnsafePointer<UInt8>?) -> PalmFit? {
    guard hand.p.count > 17 else {return nil}
    let p=hand.p
    let along=avg([p[5],p[9],p[13],p[17]])-hand.wrist
    let axisLength=length(along)
    guard axisLength>24,axisLength.isFinite else {return nil}
    let axis=along/axisLength
    let sideways=V(-axis.y,axis.x)
    let width=abs(dot(p[5]-p[17],sideways))
    guard width>20,width.isFinite else {return nil}
    let origin=hand.wrist+along*0.575
    let cell:Float=7.5
    let radius=0.37*axisLength+0.36*width
    guard origin.x.isFinite,origin.y.isFinite,radius<2000,
          origin.x>=0,origin.x<1920,origin.y>=0,origin.y<1440 else {return nil}
    // Rasterize the interior in depth texels. Each depth texel contributes
    // at most once, even for a distant hand or a foreshortened palm.
    let stride=max(1,Int(min(width,axisLength)/(cell*16)))
    let x0=max(0,Int((origin.x-radius)/cell)),x1=min(255,Int((origin.x+radius)/cell))
    let y0=max(0,Int((origin.y-radius)/cell)),y1=min(191,Int((origin.y+radius)/cell))
    var points=[PalmSample]()
    points.reserveCapacity(144)
    var coverage=0
    for y in Swift.stride(from:y0,through:y1,by:stride) {
        for x in Swift.stride(from:x0,through:x1,by:stride) {
            let delta=(V(Float(x),Float(y))+0.5)*cell-origin
            let u=dot(delta,sideways)/width
            let v=dot(delta,axis)/axisLength
            guard abs(v)<=0.365,abs(u)<=0.308+0.115*v else {continue}
            coverage+=1
            let index=y*256+(255-x)
            let z=depth[index]
            let q=confidence?[index] ?? 1
            guard z>0.16,z<3.8,q>0 else {continue}
            let w:Float=(q>=2 ? 1:0.62)/(1+3*(u*u+v*v))
            points.append(PalmSample(basis:SIMD3<Float>(1,u,v),z:z,weight:w))
        }
    }
    guard points.count>=8,points.count*4>=coverage else {return nil}
    points.sort{$0.z<$1.z}
    let median=points[points.count/2].z
    let gate:Float=min(0.085,0.054+median*0.012)
    var plane=SIMD3<Float>(1/median,0,0)
    var support:Float=0
    // Huber-like reweighting followed by a tight pass for hand/background
    // boundaries. Local coordinates keep the normal equations well scaled.
    for cutoff:Float in [0.033,0.015,0.009] {
        var lhs=simd_float3x3()
        var rhs=SIMD3<Float>.zero
        var count=0
        support=0
        for s in points where abs(s.z-median)<gate {
            let error=abs(1/dot(plane,s.basis)-s.z)
            guard error<3*cutoff else {continue}
            let r=error/cutoff
            let weight=s.weight/(1+r*r)
            let b=s.basis*weight
            lhs.columns.0 += b
            lhs.columns.1 += b*s.basis.y
            lhs.columns.2 += b*s.basis.z
            rhs += b/s.z
            count+=1
            support+=weight
        }
        guard count>=7,count*2>=points.count,support>2,
              simd_determinant(lhs)>0.000075*support*support*support else {return nil}
        plane=simd_inverse(lhs)*rhs
    }
    let anchor=hand.palm
    func intersect(_ pixel:V)->SIMD3<Float> {
        let d=pixel-origin
        let b=SIMD3<Float>(1,dot(d,sideways)/width,dot(d,axis)/axisLength)
        return k.unproject(pixel,1/dot(plane,b))
    }
    let center=intersect(anchor)
    guard abs(center.z-median)<gate else {return nil}
    let finger=intersect(anchor+axis*(0.20*axisLength))-center
    let span=intersect(anchor+sideways*(0.20*width))-center
    let up=normalize(finger)
    var normal=normalize(cross(span,up))
    if dot(normal,center)>0 {normal = -normal}
    guard -dot(normal,normalize(center))>0.13 else {return nil}
    var across=normalize(cross(up,normal))
    if across.x<0 {across = -across}
    let quality=min(1,support/(0.56*Float(coverage)))*min(1,Float(points.count)/20)
    return PalmFit(center:center,across:across,up:up,normal:normal,quality:quality)
}
