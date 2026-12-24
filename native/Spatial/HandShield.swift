import Foundation
import simd

/// Conservative visible hand surface in mirrored camera coordinates.
/// Texture coordinates are one third of the full resolution, in both axes.
struct HandShield {
    var values=[Float](repeating:0,count:640*480)

    // Fold only. Zero is palm, 1 is a gripping pad and 255 is an
    // ordinary phalanx. The nearest surface wins along with its label.
    private(set) var foldProfile:[UInt8]?
    mutating func clear() {
        foldProfile=nil
        values.withUnsafeMutableBufferPointer { b in
            b.baseAddress?.update(repeating:0,count:b.count)
        }
    }

    mutating func add(_ h:Hand,_ pose:PalmFit,_ k:MetricK,side:Float=0,jointZ:[Float]?=nil,folding:Bool=false) {
        let z=pose.center.z
        guard z>0.12,z<4.0,h.p.count>=21,h.z.count>=21,
              h.p.prefix(21).allSatisfy({abs($0.x)<8192 && abs($0.y)<8192}) else {return}
        let p=h.p.prefix(21).map{$0/3}
        let base=(p[5]+p[9]+p[13]+p[17])*0.25
        let axis=base-p[0]
        let size=length(axis)
        guard size>1 else{return}
        let unit=axis/size
        var lateral=V(-unit.y,unit.x)
        if dot(lateral,p[5]-p[17])<0 {lateral = -lateral}
        let width=min(220,max(3,h.width/3))
        // Hand.width has a wrist-length floor, useful for broad views
        // but much too wide for a palm turned towards its thin edge.
        // Fit the side silhouette as a projected elliptical cross-section.
        let edge=max(0,min(1,side))
        let pixelsPerM=length(lateral*V(k.fx,k.fy))/(3*z)
        let thickness=0.025*pixelsPerM
        let span=abs(dot(lateral,p[5]-p[17]))
        let sideWidth=min(width,max(2,hypot(span,thickness)))
        let wrist=0.295*width+edge*(min(0.295*width,0.43*sideWidth)-0.295*width)
        let root=p[0]-unit*(0.045*width)
        let pad=0.108*width
        let center=(base+p[0])*0.5
        // Convex envelope restricted to metacarpals. Extend through the
        // thenar eminence but leave the open thumb/index web unfilled.
        var pts=[root+lateral*wrist,root-lateral*wrist,p[1],
                 p[1]+(p[2]-p[1])*0.36,p[5]+lateral*pad,
                 p[9],p[13],p[17]-lateral*pad]
        for i in pts.indices {
            pts[i]+=(pts[i]-center)*0.068
            if edge>0 {
                // Narrow only the metacarpal hull. The thumb and each
                // finger retain their own articulated capsules below.
                let u=dot(pts[i]-center,lateral)
                let bound=0.5*sideWidth
                pts[i]+=lateral*((max(-bound,min(bound,u))-u)*edge)
            }
        }
        // All pairs span the convex envelope. Scan only its row interval.
        var lo=[Float](repeating:640,count:480)
        var hi=[Float](repeating:0,count:480)
        var first=480,last=0
        for i in pts.indices {
            for j in 0..<i {
                let a=pts[i],b=pts[j]
                let start=max(0,Int(ceil(min(a.y,b.y)-0.5)))
                let end=min(480,Int(ceil(max(a.y,b.y)-0.5)))
                guard start<end else{continue}
                first=min(first,start);last=max(last,end)
                let slope=(b.x-a.x)/(b.y-a.y)
                var x=a.x+(Float(start)+0.5-a.y)*slope
                for y in start..<end {
                    lo[y]=min(lo[y],x);hi[y]=max(hi[y],x)
                    x+=slope
                }
            }
        }
        let n=pose.normal
        let plane=dot(n,pose.center)
        let dx=3*n.x/k.fx,dy=3*n.y/k.fy
        let origin=dot(n,k.unproject(V(1.5,1.5),1))
        let lower=z-0.025,upper=z+0.025
        func surface(_ denominator:Float)->Float {
            guard abs(denominator)>0.05,plane*denominator>0 else{return z}
            return min(upper,max(lower,plane/denominator))
        }
        let palmZ=(h.z[0]+h.z[5]+h.z[9]+h.z[13]+h.z[17])*0.2
        let metric=z/k.fx
        func joint(_ i:Int,_ root:Int)->Float {
            // Crystal can supply a measured surface for each phalanx.
            if let jointZ,i<jointZ.count,jointZ[i]>0.16 {return jointZ[i]}
            let d=h.z[i]-palmZ
            let model=d.isFinite ? min(0.115,max(-0.115,d*metric)):0
            let pos=p[root]
            let patch=surface(origin+dx*(pos.x-0.5)+dy*(pos.y-0.5))
            let alpha:Float=i==root ? 0.10:i==root+1 ? 0.64:1
            return patch+alpha*((z+model)-patch)
        }
        if folding && foldProfile==nil {foldProfile=[UInt8](repeating:0,count:640*480)}
        values.withUnsafeMutableBufferPointer { buffer in
            guard let dst=buffer.baseAddress else{return}
            if first<last {
                for y in first..<last {
                    let a=Int(ceil(max(0,min(640,lo[y]-0.5))))
                    let b=Int(ceil(max(0,min(640,hi[y]-0.5))))
                    guard a<b else{continue}
                    var denom=origin+dy*Float(y)+dx*Float(a)
                    for i in y*640+a..<y*640+b {
                        let d=surface(denom)-0.004
                        if dst[i]==0 || d<dst[i] {
                            dst[i]=d
                            if folding {foldProfile?[i]=0}
                        }
                        denom+=dx
                    }
                }
            }
            for finger in 0..<5 {
                let m=1+finger*4
                let broad=width*([Float(0.145),0.119,0.120,0.111,0.098][finger])
                let narrow=pixelsPerM*([Float(0.010),0.0085,0.0085,0.008,0.007][finger])
                let full=broad+edge*(min(broad,max(1,narrow))-broad)
                // The old capsules include a safety margin for snow bloom.
                // For Fold, fit the visible shaft and cap its metric width.
                let radius=folding ? max(0.85,min(full*0.82,narrow)):full
                let grip=folding && (finger==0 || finger==2 || finger==4)
                var za=joint(m,m)
                for j in 0..<3 {
                    let a=p[m+j]
                    let ra=radius*(1-0.095*Float(j))
                    let dr = -radius*0.095
                    // Landmark 4/8/12/16/20 is already at the tip. Pull
                    // the centre of the round cap inside the end joint.
                    let tip=p[m+j+1],axis=tip-a
                    let trim:Float=folding && j==2 ? min(0.48,0.65*(ra+dr)/max(0.1,length(axis))):0
                    let b=tip-axis*trim,v=b-a
                    let inv:Float=1/max(0.0001,dot(v,v))
                    let zb=joint(m+j+1,m)
                    let x0=max(0,Int(floor(min(a.x,b.x)-ra)))
                    let x1=min(640,Int(ceil(max(a.x,b.x)+ra)))
                    let y0=max(0,Int(floor(min(a.y,b.y)-ra)))
                    let y1=min(480,Int(ceil(max(a.y,b.y)+ra)))
                    if x0<x1 && y0<y1 {
                        for y in y0..<y1 {
                            let yy=Float(y)+0.5-a.y
                            for x in x0..<x1 {
                                let d=V(Float(x)+0.5-a.x,yy)
                                let t=min(1,max(0,dot(d,v)*inv))
                                let r=ra+t*dr
                                let e=d-v*t
                                let e2=dot(e,e)
                                if e2>r*r {continue}
                                let i=y*640+x
                                // LiDAR measures the near skin. A flat disc
                                // pushed another 4 mm forward can wrongly
                                // erase a panel in front of the finger.
                                var delta:Float = -0.004
                                var tag:UInt8=0
                                if folding {
                                    let off=e2/max(0.0001,r*r)
                                    let pad:Float=grip && j==2 ? smooth((t-0.15)/0.65):0
                                    delta=0.005*off*off-0.002*pad
                                    tag=UInt8(255-254*pad)
                                }
                                let zz=max(0.10,za+(zb-za)*t+delta)
                                if dst[i]==0 || zz<dst[i] {
                                    dst[i]=zz
                                    if folding {foldProfile?[i]=tag}
                                }
                            }
                        }
                    }
                    za=zb
                }
            }
        }
    }
}
