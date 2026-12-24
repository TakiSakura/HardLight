import Foundation
import simd

// World-space mesh retained until the next camera sample. A partial
// snowflake has both tips on the same curve as its complete neighbours.
struct SnowPatch {
    var flake:SnowSprite
    var mesh:[SIMD4<Float>]
    let head:XYZ
    let tail:XYZ
    let center:XYZ
    init(_ sprite:SnowSprite,_ k:MetricK,_ world:(Float,Float)->XYZ) {
        let a=world(-1,0),b=world(1,0),mid=world(0,0)
        head=a;tail=b;center=mid
        var s=sprite
        s.pose.lowHalf=k.project(mid)
        s.style.z=1
        s.surface.w=1
        flake=s
        var out=[SIMD4<Float>]()
        out.reserveCapacity(110)
        for col in 0...54 {
            let x=Float(col)/24-1.125
            for y:Float in [-1.125,1.125] {
                let p=world(x,y)
                let z=max(0.095,p.z)
                let uv=k.project(XYZ(p.x,p.y,z))
                out.append(SIMD4(uv.x,uv.y,z,1))
            }
        }
        mesh=out
    }
    static func flat(_ sprite:SnowSprite,_ k:MetricK,_ z0:Float,_ z1:Float)->SnowPatch {
        let along=V(cos(sprite.pose.w),sin(sprite.pose.w))
        let down=V(-along.y,along.x)
        // Pinch 0 is the positive spoke in SnowArt.draw. Interpolate in
        // inverse Z to keep both measured screen endpoints exact.
        return SnowPatch(sprite,k) { x,y in
            let z=1/max(0.2,(0.5+0.5*x)/z0+(0.5-0.5*x)/z1)
            return k.unproject(sprite.center+sprite.radius*(along*x+down*y),z)
        }
    }
}

// The incoming plane has two measured pinch depths. Re-parameterize its
// six identical spokes so that only the shortest turn (at most 30 degrees)
// is required to put one spoke along the chain. No second copy or crossfade.
private struct SweepTurn {
    let seed:SnowSprite
    let depths:V
    let start:Double
    static let revealDuration:Double=0.20
    static func ease(_ phase:Double)->Float {
        let u=min(1,max(0,phase))
        return Float(u*u*u*(10+u*(6*u-15)))
    }

    func patch(_ age:Double,_ k:MetricK,_ direction:Float,_ yaw:Float,
               _ seedZ:Float,_ radius:Float,_ orbitRadius:Float)->SnowPatch {
        let u=Self.ease(age/SnowOrbit.turnDuration)
        let rotation=seed.pose.w.remainder(dividingBy:Float.pi/3)*(1-u)
        let along=V(cos(rotation),sin(rotation))
        let down=V(-along.y,along.x)
        let original=V(cos(seed.pose.w),sin(seed.pose.w))
        let angle=yaw*u
        let tangent=XYZ(cos(angle),0,sin(angle))
        let inward=XYZ(-sin(angle),0,cos(angle))
        let curvature=u/orbitRadius
        var flake=seed
        flake.pose.z=seed.radius+(k.fx*radius/seedZ-seed.radius)*u
        return SnowPatch(flake,k) { x,y in
            let uv=along*(direction*x)+down*y
            // Apply the original pinhole tilt in the original spoke basis.
            let axis=dot(uv,original)
            let inv=(0.5+0.5*axis)/depths.x+(0.5-0.5*axis)/depths.y
            let z=1/max(0.2,inv*(1-u)+u/seedZ)
            let pivot=k.unproject(seed.center,z)
            let dx=uv.x*(seed.radius*z/k.fx*(1-u)+radius*u)
            let dy=uv.y*(seed.radius*z/k.fy*(1-u)+radius*u)
            // Roll the plane progressively onto a cylinder. The chord
            // formula avoids precision loss as curvature approaches zero.
            let half=0.5*dx*curvature
            let chord=abs(half)<0.0001 ? dx:dx*sin(half)/half
            let offset=tangent*(chord*cos(half))+inward*(chord*sin(half))
            return pivot+offset+XYZ(0,dy,0)
        }
    }
}

// Freeze a single horizontal circle in mirrored camera metres. The torso
// locates it once. The only live geometric input is distance along the arc.
struct SnowOrbit {
    static let turnDuration:Double=1.0/3.0
    let center:XYZ
    let orbitRadius:Float
    let radius:Float
    let limit:Float
    let guide:[XYZ]
    private let direction,startAngle:Float
    private let originX,gate,span:Float
    private let links:Int
    private let anchor:[XYZ]
    private var time:Double
    private var pull:Float=0
    private var turn:SweepTurn?
    var transitioning:Bool {turn != nil}
    private(set) var progress:Float=0
    private(set) var iceProgress:Float=0
    private(set) var axis:SnowPatch?
    private(set) var locked=false
    private(set) var ready=false
    private(set) var travel:Float=0
    private(set) var diagram=[XYZ]()

    init(_ flake:SnowSprite,_ k:MetricK,_ body:SnowBody,_ seedZ:Float,_ entry:V,_ t:Double,sweep:V?=nil) {
        if let sweep {turn=SweepTurn(seed:flake,depths:sweep,start:t)}
        let pickup=k.unproject(flake.center,seedZ)
        let sign:Float=entry.x<0 ? -1:1
        // The seed stays on the circle even for an off-centre catch.
        // Limit the offset when a very wide catch would hit the lens.
        let dz=max(0.24,body.front.z+0.10-pickup.z)
        let nearRoom=max(0,pickup.z-0.18)
        let reach=min(1.60*dz,sqrt(nearRoom*(2*dz+nearRoom)))
        let dx=min(reach,max(-reach,pickup.x-body.front.x))
        let c=pickup+XYZ(-dx,0,dz)
        let R=hypot(dx,dz)
        let angle=atan2(dx,dz)
        let r=min(0.135,0.31*R,max(0.045,flake.radius*seedZ/k.fx*0.72))
        // Finish on a complete flake and leave room for the user's wrist
        // inside the camera image. These distances are fixed at pickup.
        let n=min(23,max(1,Int((((2.38-sign*angle)*R/r-1)*0.5).rounded())))
        let end=Float(2*n+1)*r
        links=n
        let room=sign>0 ? 1920-flake.center.x:flake.center.x
        let finish=max(80,room-min(140,0.15*room))
        let start=min(0.18*finish,0.64*flake.radius)
        originX=flake.center.x
        gate=start;span=finish-start
        center=c;orbitRadius=R;direction=sign;startAngle=angle
        radius=r;limit=end;time=t
        let shoulder=body.front+XYZ(0,0,0.1)
        let half=XYZ(body.halfWidth,0,0)
        anchor=[shoulder-half,body.front,shoulder+half]
        guide=(0...96).map { i in
            let s = -r+Float(i)/96*(end+r)
            let theta=angle+sign*s/R
            return c+XYZ(R*sin(theta),0,-R*cos(theta))
        }
    }

    private func point(_ s:Float,_ height:Float=0)->XYZ {
        let theta=startAngle+direction*s/orbitRadius
        return center+XYZ(orbitRadius*sin(theta),height,-orbitRadius*cos(theta))
    }

    // The palm owns the entire track from pickup. Only draw the part
    // not yet covered by ice. While the first spoke turns, its centre
    // stays put, so start there instead of bending the track to its tip.
    private func filament(_ k:MetricK,_ seed:SnowPatch?,_ covered:Float)->SnowPatch? {
        guard travel>covered else {return nil}
        let start:Float=seed==nil ? covered:0
        let half=(travel-start)*0.5
        let px=k.fx*half/point(start+half).z
        let band:Float=18
        var line=SnowSprite(.zero,px,0,1,1,1,-2)
        var bridge:Float=1
        if let seed {
            let gap=distance(k.project(seed.tail),k.project(point(radius)))
            bridge=smooth(gap/10)
        }
        line.handoff=SIMD4((covered-start)/half-1,bridge,band,0)
        return SnowPatch(line,k) { x,y in
            let p=point(start+(1+x)*half)
            return p+XYZ(0,y*band*p.z/k.fy,0)
        }
    }

    // Position, not accumulated motion. Identical horizontal coordinates
    // produce the same length regardless of wrist height or optical depth.
    private mutating func advance(_ x:Float,_ dt:Float) {
        let target=clip((direction*(x-originX)-gate)/span)
        let error=target-pull
        let pixels=abs(error)*span
        // Dampen resting tremor without a wide dead band. Approaching the
        // same X from either direction must converge to the same length.
        if pixels<=0.30 || ((target==0 || target==1) && pixels<=2) {
            pull=target
            return
        }
        let rate:Float=13+100*smooth((pixels-1)/33)
        let delta=error*(1-exp(-rate*dt))
        let step=min(0.20,dt*7.5)
        pull=clip(pull+min(step,max(-step,delta)))
    }

    mutating func row(_ palmX:Float?,_ k:MetricK,_ t:Double)->[SnowPatch] {
        let dt=Float(min(0.070,max(0.001,t-time)))
        time=t
        if let x=palmX,x.isFinite {advance(x,dt)}
        return render(pull,k,t)
    }

    // Use the same geometry for the live camera and the camera-free preview.
    // The input filter keeps following the palm during the single entry turn.
    mutating func render(_ requested:Float,_ k:MetricK,_ t:Double)->[SnowPatch] {
        let r=radius
        // Never time-scale the palm or the top view by the animation.
        progress=clip(requested)
        travel=r+progress*(limit-r)
        var view=anchor
        for i in 0...48 {view.append(point(-r+Float(i)/48*(travel+r)))}
        diagram=view
        if travel>=2*r {locked=true}

        var reveal:Float=1
        var seed:SnowPatch?
        if let turn {
            let seatedAt=turn.start+Self.turnDuration
            if t<seatedAt {
                seed=turn.patch(t-turn.start,k,direction,startAngle,center.z-orbitRadius*cos(startAngle),r,orbitRadius)
            }
            reveal=SweepTurn.ease((t-seatedAt)/SweepTurn.revealDuration)
            if t>=turn.start+(Self.turnDuration+SweepTurn.revealDuration) {self.turn=nil}
        }
        iceProgress=progress*reveal
        let covered=r+iceProgress*(limit-r)
        axis=filament(k,seed,covered)
        ready = !transitioning && locked && covered>=2*r
        let extent=iceProgress*Float(links)

        // Every column, including the first flake and a growing final
        // spoke, is evaluated directly at arc length s. No moving offsets.
        var row=[SnowPatch]()
        let count=min(links+1,1+Int(ceil(extent)))
        for i in 0..<count {
            if i==0,let seed {row.append(seed);continue}
            let start=Float(2*i-1)*r
            let progress:Float=i==0 ? 1:clip(extent-Float(i-1))
            guard progress>0.0001 else {break}
            let z=point(start+r*progress).z
            var flake=SnowSprite(.zero,k.fx*r/z,0,1,1,1,i==0 ? 0:-1)
            if i>0 {
                let next=i==links ? smooth((progress-0.52)/0.48):clip(extent-Float(i))
                flake.openLink(progress,next:next)
            }
            row.append(SnowPatch(flake,k) { x,y in
                point(start+(x+1)*r*progress,y*r*progress)
            })
        }
        return row
    }
}
