import Foundation
import simd

/// Metres in the mirrored camera frame. The origin is a point on the
/// front of the chest, not the centre of an assumed circular torso.
struct SnowBody {
    let front:XYZ
    let right:XYZ
    let halfWidth:Float
}

private struct ChestSample {
    let basis:XYZ
    let z,weight:Float
}

private struct ArmPatch {
    let a,ab:V
    let inverseLength2,radius2:Float
    init(_ a:V,_ b:V,_ r:Float) {
        self.a=a;ab=b-a
        inverseLength2=1/max(1,dot(ab,ab))
        radius2=r*r
    }
    func covers(_ pixel:V)->Bool {
        let d=pixel-a
        let v=d-ab*clip(dot(d,ab)*inverseLength2)
        return dot(v,v)<radius2
    }
}

struct SnowBodyTracker {
    private var body:SnowBody?
    private var seen:Double = -10
    private var jump:XYZ?
    private var votes=0

    mutating func update(_ frame:ShoulderFrame?,_ hands:[Hand],_ k:MetricK,
                         _ z:UnsafePointer<Float>,_ q:UnsafePointer<UInt8>?,_ t:Double)->SnowBody? {
        let elapsed=t-seen
        if elapsed>0.30 || elapsed<0 {self=SnowBodyTracker()}
        guard let frame,let next=estimate(frame,hands,k,z,q) else{return body}
        guard let old=body else{seen=t;body=next;return next}
        let dt=Float(min(0.07,max(0.001,elapsed)))
        let delta=next.front-old.front
        // An isolated depth jump, background hit or shoulder swap must
        // not move every crystal. Require repeated support to reacquire.
        if abs(delta.z)>0.075+dt*1.8 || length(delta)>0.14+dt*1.6 ||
           abs(next.halfWidth-old.halfWidth)>0.066 || dot(next.right,old.right)<0.74 {
            if let jump,distance(jump,next.front)<0.08 {votes+=1}
            else {votes=1}
            jump=next.front
            if votes<3 {return old}
        }
        jump=nil;votes=0
        let speed=smooth((length(delta)-0.007)/0.070)
        let a=1-exp(-dt*(12+24*speed))
        let b=1-exp(-dt*(9+17*smooth((1-dot(next.right,old.right))/0.055)))
        let w=1-exp(-dt*5)
        let result=SnowBody(front:old.front+a*delta,
                            right:normalize(old.right+b*(next.right-old.right)),
                            halfWidth:old.halfWidth+w*(next.halfWidth-old.halfWidth))
        body=result;seen=t
        return result
    }

    private func estimate(_ frame:ShoulderFrame,_ hands:[Hand],_ k:MetricK,
                          _ depth:UnsafePointer<Float>,_ quality:UnsafePointer<UInt8>?)->SnowBody? {
        let span=frame.span
        guard span>120,span<1960,length(frame.axis)>0.5 else{return nil}
        var axis=normalize(frame.axis)
        if axis.x<0 {axis = -axis}
        guard axis.x>0.76 else{return nil}
        let down=V(-axis.y,axis.x)
        let origin=frame.center+down*(0.24*span)
        var excluded=[ArmPatch]()
        for hand in hands where hand.p.count>=21 {
            let width=hand.width
            guard width.isFinite,width>10 else{continue}
            let base=hand.wrist
            let row=avg([hand.p[5],hand.p[9],hand.p[13],hand.p[17]])
            excluded.append(ArmPatch(base,row,0.62*width+9))
            excluded.append(ArmPatch(base,base+(base-row)*0.90,0.40*width+9))
            for tip in [4,8,12,16,20] {
                excluded.append(ArmPatch(hand.p[tip-3],hand.p[tip-1],0.18*width+9))
                excluded.append(ArmPatch(hand.p[tip-1],hand.p[tip],0.15*width+9))
            }
        }
        var samples=[ChestSample]()
        samples.reserveCapacity(91)
        var patch=[Float]()
        patch.reserveCapacity(9)
        // Sample inside the shoulder silhouette. Position each observation
        // on its real depth texel to keep the slope valid after mirroring.
        for j in -3...3 {for i in -6...6 {
            let p=origin+span*(axis*(Float(i)*0.059)+down*(Float(j)*0.055))
            guard p.x>=7.5,p.y>=7.5,p.x<1912.5,p.y<1432.5 else{continue}
            let x=255-Int(p.x/7.5),y=Int(p.y/7.5)
            let uv=(V(Float(255-x),Float(y))+0.5)*7.5
            if excluded.contains(where:{$0.covers(uv)}) {continue}
            patch.removeAll(keepingCapacity:true)
            var high=0
            for b in -1...1 {for a in -1...1 {
                let index=(y+b)*256+x+a
                let d=depth[index],q=quality?[index] ?? 1
                if d>0.22,d<3.7,q==1 || q==2 {
                    patch.append(d)
                    if q==2 {high+=1}
                }
            }}
            guard patch.count>=4 else{continue}
            patch.sort()
            let d=patch[patch.count/2]
            guard patch[3*patch.count/4]-patch[patch.count/4]<0.052 else{continue}
            let delta=(uv-origin)/span
            let u=dot(delta,axis),v=dot(delta,down)
            let w=(0.60+0.40*Float(high)/Float(patch.count))/(1+5*u*u+6*v*v)
            samples.append(ChestSample(basis:XYZ(1,u,v),z:d,weight:w))
        }}
        guard samples.count>=12 else{return nil}

        // 1/Z is affine in image coordinates on a plane. Use widely
        // separated pairs to initialize yaw before rejecting outliers.
        var slopes=[Float]()
        slopes.reserveCapacity(240)
        for i in samples.indices {
            let a=samples[i]
            for j in 0..<i {
                let b=samples[j]
                let diff=a.basis-b.basis
                if abs(diff.z)<0.027 && abs(diff.y)>0.23 {
                    slopes.append((1/a.z-1/b.z)/diff.y)
                }
            }
        }
        guard slopes.count>=5 else{return nil}
        slopes.sort()
        let slope=slopes[slopes.count/2]
        let offsets=samples.map{1/$0.z-slope*$0.basis.y}.sorted()
        var plane=XYZ(offsets[offsets.count/2],slope,0)
        for threshold:Float in [0.045,0.028,0.017] {
            var matrix=simd_float3x3()
            var rhs=XYZ.zero
            var count=0,left=0,right=0
            var support:Float=0
            for s in samples {
                let error=abs(1/dot(s.basis,plane)-s.z)
                guard error<3.2*threshold else{continue}
                let r=error/threshold
                let weight=s.weight/(1+r*r)
                let v=s.basis*weight
                matrix.columns.0+=v
                matrix.columns.1+=v*s.basis.y
                matrix.columns.2+=v*s.basis.z
                rhs+=v/s.z
                count+=1;support+=weight
                if s.basis.y < -0.08 {left+=1}
                if s.basis.y > 0.08 {right+=1}
            }
            guard count>=12,count*2>=samples.count,left>=3,right>=3,
                  simd_determinant(matrix)>0.000035*support*support*support else{return nil}
            plane=simd_inverse(matrix)*rhs
        }
        let z=1/plane.x
        guard z>0.22,z<3.7,abs(plane.y)<plane.x*0.94 else{return nil}
        let a=k.unproject(origin-axis*(span*0.5),1/(plane.x-0.5*plane.y))
        let b=k.unproject(origin+axis*(span*0.5),1/(plane.x+0.5*plane.y))
        let half=distance(a,b)*0.5
        guard half>0.095,half<0.36 else{return nil}
        let direction=normalize(b-a)
        guard direction.x>0.42,abs(direction.y)<0.55,abs(direction.z)<0.84 else{return nil}
        return SnowBody(front:k.unproject(origin,z),right:direction,halfWidth:half)
    }
}
