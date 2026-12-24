import Foundation
import simd

// A contact frame is expressed in camera metres, independently of the
// fan's control handles. The first spoke of each crystal follows the fingers.
struct PalmContact {
    let point,normal,up:XYZ
    let radius:Float

    func place(_ flake:inout SnowSprite,_ k:MetricK,_ reference:Float) {
        let n=normal
        let lateral=V(n.x,n.y)
        let s=length(lateral)
        let axis=s>0.00001 ? lateral/s:V(1,0)
        let ex=XYZ(axis.x*n.z,axis.y*n.z,-s)
        let ey=XYZ(-axis.y,axis.x,0)
        let roll=atan2(dot(up,ey),dot(up,ex))
        let r=radius/point.z
        flake.pose.lowHalf=k.project(point)
        flake.pose.z=r*k.fx
        flake.pose.w=roll
        flake.plate(axis:axis,tilt:atan2(s,n.z),radiusOverFocal:r,principal:k.principal)
        flake.orbit.z=point.z/reference-1
    }
}

private func unit3(_ v:XYZ,_ fallback:XYZ)->XYZ {
    let d=length(v)
    return d>0.00001 && d.isFinite ? v/d:fallback
}

// Lift each extended finger's image direction into the measured palm
// plane. A curled finger or an edge-on hand can't supply a reliable roll.
private func cardFingerAxis(_ h:Hand,_ k:MetricK,_ n:XYZ,_ fallback:XYZ)->XYZ {
    guard h.p.count>=21 else {return fallback}
    var sum=XYZ.zero
    var total:Float=0
    for i in [5,9,13,17] {
        let a=h.p[i],b=h.p[i+3]
        let span=distance(a,b)
        let chain=distance(a,h.p[i+1])+distance(h.p[i+1],h.p[i+2])+distance(h.p[i+2],b)
        guard span>max(8,0.22*h.width),span>0.82*chain else {continue}
        let ray=k.unproject(a,1),delta=k.unproject(b,1)-ray
        let den=dot(ray,n)
        guard abs(den)>0.24 else {continue}
        let along=unit3(delta-ray*(dot(n,delta)/den),fallback)
        let weight=(i==9 ? 2:1)*smooth((dot(along,fallback)-0.50)/0.32)*smooth((span/chain-0.82)/0.14)
        sum+=weight*along
        total+=weight
    }
    let confidence=smooth((total-1)/2)*smooth((abs(dot(n,normalize(k.unproject(h.palm,1))))-0.28)/0.25)
    return unit3(fallback+(unit3(sum,fallback)-fallback)*confidence,fallback)
}

struct ContactFilter {
    private var previous:Double = -10
    private var radius:Float=0.032
    private(set) var pixel:V?
    private var normal:XYZ?
    private var heldOffset=XYZ.zero
    private var up:XYZ?

    mutating func update(_ raw:PalmFit,_ origin:PalmFit,_ h:Hand?,_ k:MetricK,
                         _ time:Double,_ back:Bool,_ edge:Bool,_ assisted:Bool,
                         _ predicted:Bool,cards:Bool=false)->PalmContact {
        if time-previous>0.35 {self=ContactFilter()}
        let dt=Float(max(0.002,min(0.05,time-previous)))
        previous=time
        let measured=raw.normal
        let signed=back ? -measured:measured
        var target=signed
        var finger=raw.up
        var point=origin.center+heldOffset
        if let h,!predicted {
            let p=h.p
            let mcp=avg([p[5],p[9],p[13],p[17]])
            let mid=h.wrist+(mcp-h.wrist)*0.565
            let old=pixel ?? mid
            let motion=distance(mid,old)/max(25,h.width)
            let alpha=1-exp(-dt*(24+116*smooth((motion-0.01)/0.09)))
            let uv=old+(mid-old)*alpha
            pixel=uv
            let originRay=normalize(raw.center)
            let facing=abs(dot(measured,originRay))
            func hit(_ v:V)->XYZ {
                let ray=k.unproject(v,1)
                let den=dot(ray,measured)
                let z=abs(den)>0.15 ? dot(raw.center,measured)/den:raw.center.z
                return ray*min(raw.center.z+0.07,max(raw.center.z-0.07,z))
            }
            // Anchor the release at the centre of the palm patch, not the
            // tracker crop centre. Preserve the hidden-palm displacement.
            point=hit(uv)+(origin.center-raw.center)
            heldOffset=point-origin.center
            let span=distance(hit(p[5]),hit(p[17]))
            let height=distance(hit(mcp),hit(h.wrist))
            if !edge && !assisted && facing>0.48 && span>0.032 && span<0.123 && height>0.038 && height<0.155 {
                let ideal=max(0.021,min(0.044,0.48*span,0.40*height))
                radius+=(ideal-radius)*(1-exp(-dt*6))
            }
            // Supplement a foreshortened, low-support plane with a model
            // normal from wrist and four proximal joints. Never use curled
            // fingertips to define the contact plane.
            if h.z.count>=21 {
                let z0=(h.z[0]+h.z[5]+h.z[9]+h.z[13]+h.z[17])*0.20
                func joint(_ i:Int)->XYZ {
                    let d=(h.z[i]-z0)*raw.center.z/k.fx
                    return k.unproject(p[i],raw.center.z+max(-0.095,min(0.095,d)))
                }
                let across=joint(5)-joint(17)
                let along=(joint(5)+joint(9)+joint(13)+joint(17))*0.25-joint(0)
                var prior=unit3(cross(across,along),signed)
                if dot(prior,signed)<0 {prior = -prior}
                let uncertainty=clip((0.80-raw.quality)/0.60)
                let response:Float=assisted ? 0.48:edge ? 0.38:0.28*uncertainty
                if dot(prior,signed)>0.35 {
                    target=unit3(signed+(prior-signed)*response,signed)
                }
                finger=unit3(hit(mcp)-hit(h.wrist),raw.up)
                if facing<0.35 || assisted {finger=unit3(along,raw.up)}
            }
        } else {pixel=nil}
        // The two sides of a plane are equivalent for fitting. Orient the
        // signed normal consistently during edge views and short dropouts.
        var n=target
        if let old=normal {
            if predicted {n=old}
            else if dot(old,target) > -0.35 {
                let motion=smooth((1-dot(old,target))/0.055)
                let rate:Float=assisted ? 17:edge ? 21:48+58*motion
                n=unit3(old+(target-old)*(1-exp(-dt*rate)),target)
            }
        }
        normal=n
        let fallback=abs(n.y)<0.88 ? XYZ(0,-1,0):XYZ(1,0,0)
        let ortho=normalize(fallback-n*dot(fallback,n))
        var arm=unit3(finger-n*dot(finger,n),ortho)
        if cards,!predicted,let h {
            arm=cardFingerAxis(h,k,n,arm)
        }
        let last=up ?? arm
        let beta=1-exp(-dt*(30+55*smooth((1-dot(arm,last))/0.07)))
        let next=predicted ? last:last+(arm-last)*beta
        let radial=unit3(next-n*dot(next,n),arm)
        up=radial
        // Allow for the thickness of the crystal's raised ridges. A back
        // view keeps the existing hidden release point behind the hand.
        if !back {point+=n*min(0.003,radius*0.08)}
        return PalmContact(point:point,normal:n,up:radial,radius:min(radius,point.z*0.22))
    }
}
