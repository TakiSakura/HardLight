import Foundation
import simd

// Full 3D frames preserve wrist roll as well as the inclination of a palm.
// This basis has local X along the first branch, Z normal to the crystal.
private func palmFrame(_ contact:PalmContact)->simd_quatf {
    let n=normalize(contact.normal)
    let y=normalize(cross(n,contact.up))
    return simd_quatf(simd_float3x3(columns:(cross(y,n),y,n))).normalized
}

// Keep the last displayed 3D anchors and handles together. Interpolate
// before projection so card roll, depth tests and the inset agree.
struct CardLayout {
    let left,right:PalmContact
    let path:SpaceBezier
    let span:Float
    func toward(_ target:CardLayout,_ w:Float)->CardLayout {
        func mix(_ a:XYZ,_ b:XYZ)->XYZ {a+(b-a)*w}
        func move(_ a:PalmContact,_ b:PalmContact)->PalmContact {
            let q=simd_slerp(palmFrame(a),palmFrame(b),w).normalized
            return PalmContact(point:mix(a.point,b.point),normal:q.act(XYZ(0,0,1)),
                               up:q.act(XYZ(1,0,0)),radius:a.radius+(b.radius-a.radius)*w)
        }
        return CardLayout(left:move(left,target.left),right:move(right,target.right),
                          path:SpaceBezier(mix(path.a,target.path.a),mix(path.b,target.path.b),
                                           mix(path.c,target.path.c),mix(path.d,target.path.d)),
                          span:span+(target.span-span)*w)
    }
}

struct PalmBlend {
    let left,right:PalmContact
    let frame:simd_quatf
    let axis:XYZ
    let radians:Float
    static func weight(_ s:Float)->Float {s*0.58+smooth(s)*0.42}
    func pose(_ fraction:Float,_ point:XYZ,_ pitch:Float)->PalmContact {
        if fraction<=0 {return left}
        if fraction>=1 {return right}
        let s=clip(fraction)
        // Mild easing next to the hands. Do not quantize spin to 60°:
        // each visible branch should move continuously as a wrist rotates.
        let w=PalmBlend.weight(s)
        let q=(frame*simd_quatf(angle:radians*w,axis:axis)).normalized
        let normal=q.act(XYZ(0,0,1)),up=q.act(XYZ(1,0,0))
        let ends=left.radius+(right.radius-left.radius)*w
        let middle=min(0.047,max(ends*0.73,min(ends*1.23,pitch*0.76)))
        let r=ends+(middle-ends)*smooth(4*s*(1-s))
        return PalmContact(point:point,normal:normal,up:up,radius:min(r,point.z*0.22))
    }
}

struct BlendHistory {
    private var previous:simd_quatf?
    private var lastTime:Double = -20
    private var priorAxis=XYZ(1,0,0)
    mutating func make(_ l:PalmContact,_ r:PalmContact,_ t:Double,cards:Bool=false)->PalmBlend {
        let a=palmFrame(l),b=palmFrame(r)
        var delta=(a.inverse*b).normalized
        // The two quaternion signs represent the same endpoint. Track the
        // signed lift in time so a 179° to 181° flip keeps its direction.
        if let old=previous,t-lastTime<0.32 {
            if dot(delta.vector,old.vector)<0 {delta=simd_quatf(vector:-delta.vector)}
        } else if delta.real<0 {delta=simd_quatf(vector:-delta.vector)}
        // Counter-rotating wrists can leave the signed lift near a full
        // revolution even with identical end poses. For cards, allow only
        // a small hysteresis band (about 8 degrees) past a half-turn.
        if cards && delta.real < -0.07 {delta=simd_quatf(vector:-delta.vector)}
        let m=length(delta.imag)
        let direction=m>0.00001 ? delta.imag/m:priorAxis
        if m>0.00001 {priorAxis=direction}
        lastTime=t;previous=delta
        return PalmBlend(left:l,right:r,frame:a,axis:direction,radians:2*atan2(m,delta.real))
    }
}

// A card has a directed face but its physical plane is unchanged
// by a half-turn about the long edge. Interpolate the two possible
// right-hand frames, using the actual palm angles and arc position.
struct CardPlanes {
    private let left,reverse:simd_quatf
    private let opposition:Float
    init(_ a:PalmContact,_ b:PalmContact) {
        left=palmFrame(a)
        reverse=(palmFrame(b)*simd_quatf(ix:1,iy:0,iz:0,r:0)).normalized
        let cosine=max(-1,min(1,dot(a.normal,b.normal)))
        // Squared distances to the two signed normals give continuous
        // weights. No camera-relative target or common edge-on pose.
        let same=1+cosine,opposite=1-cosine
        opposition=opposite*opposite/(same*same+opposite*opposite)
    }

    func orientation(_ direct:simd_quatf,_ s:Float,_ previous:simd_quatf?)->simd_quatf {
        let w=PalmBlend.weight(s)
        var plane=simd_slerp(left,reverse,w).normalized
        let normal=XYZ(0,0,1)
        // Retain a layer's visible side as it slides through the centre.
        let prior=previous ?? direct
        if dot(plane.act(normal),prior.act(normal))<0 {
            plane=plane*simd_quatf(ix:1,iy:0,iz:0,r:0)
        }
        return simd_slerp(direct,plane,opposition).normalized
    }
}

// When the preferred rotation reverses near 180 degrees, a middle
// card can have two nearly opposite candidate poses. Bound only its
// angular step. Positions, endpoints and normal wrist motion stay direct.
struct CardTurns {
    private var frames=[simd_quatf?](repeating:nil,count:CardFan.limit)
    private var last:Double?
    private var maxStep:Float = .pi
    mutating func begin(_ time:Double,_ count:Int) {
        let elapsed=time-(last ?? (time-1))
        last=time
        maxStep=elapsed>0 ? min(.pi,Float(elapsed)*24):.pi
        for i in min(count,frames.count)..<frames.count {frames[i]=nil}
    }
    mutating func orient(_ input:PalmContact,_ layer:Int,_ planes:CardPlanes,_ fraction:Float)->PalmContact {
        guard layer>=2 && layer<frames.count else{return input}
        let previous=maxStep < .pi ? frames[layer]:nil
        var q=planes.orientation(palmFrame(input),fraction,previous)
        if let previous {
            let angle=2*acos(min(1,abs(dot(previous.vector,q.vector))))
            if angle>maxStep {q=simd_slerp(previous,q,maxStep/angle).normalized}
        }
        frames[layer]=q
        return PalmContact(point:input.point,normal:q.act(XYZ(0,0,1)),up:q.act(XYZ(1,0,0)),radius:input.radius)
    }
}

// Critically damped response in a pinhole chart (u/f, v/f, depth).
// A bad Z estimate therefore cannot pull both screen coordinates with it.
// Use signed speed and the real capture interval, not display frame count.
struct GuideSpring {
    private var x:XYZ?,v=XYZ.zero
    mutating func push(_ target:XYZ,_ dt:Float,_ rate:Float,_ speed:Float,_ transport:XYZ?=nil)->XYZ {
        guard var last=x else {x=target;return target}
        if let transport {
            let remaining=target-last
            if dot(transport,remaining)>0 {
                let along=dot(transport,remaining)/max(1e-10,length_squared(transport))
                let follow=min(1,along)
                last+=transport*(follow+(1-follow)*smooth((along-0.52)/0.32))
            }
            // Clear stored momentum on stops and direction changes.
            if dot(v,target-last)<=0 {v = .zero}
            else {v*=min(1,0.8*rate*length(target-last)/max(1e-6,length(v)))}
        }
        let error=last-target
        let j=v+rate*error
        let decay=exp(-rate*dt)
        var dx=target+(error+j*dt)*decay-last
        v=(v-j*(rate*dt))*decay
        let bound=min(1,speed*dt/max(0.000001,length(dx)))
        dx*=bound;v*=bound
        x=last+dx
        return last+dx
    }
}

private struct SeatSpring {
    var xy=GuideSpring(),depth=GuideSpring()
    var frame:simd_quatf?
    mutating func update(_ pose:PalmContact,_ dt:Float,_ weak:Bool,_ cue:MotionCue?,cards:Bool)->PalmContact {
        let p=pose.point
        var target=XYZ(p.x/p.z,p.y/p.z,0)
        var xyRate:Float=weak ? 51:78,zRate:Float=weak ? 31:46
        if let cue {
            target+=cue.correction
            xyRate=weak ? 45+100*cue.drive:56+116*cue.drive
            if cards {xyRate+=(36-xyRate)*(1-cue.drive)}
            xyRate+=(54-xyRate)*cue.steady
            zRate=weak ? 30+13*cue.depthDrive:39+33*cue.depthDrive
        }
        let uv=xy.push(target,dt,xyRate,4.0,cue?.transport)
        let z=depth.push(XYZ(p.z,0,0),dt,zRate,1.80,cue==nil ? nil:.zero).x
        let goal=palmFrame(pose)
        var q=goal
        if let prev=frame {
            let angle=2*acos(min(1,abs(dot(prev.vector,goal.vector))))
            let rate:Float=weak ? 13:26
            let mix=min(1-exp(-rate*dt),dt*(weak ? 5.5:10)/max(0.0001,angle))
            q=simd_slerp(prev,goal,mix).normalized
        }
        frame=q
        return PalmContact(point:XYZ(uv.x*z,uv.y*z,z),normal:q.act(XYZ(0,0,1)),up:q.act(XYZ(1,0,0)),radius:pose.radius)
    }
}

// Work only on dimensionless control vectors. Never filter the seats
// or the card spacing through this history.
private struct CardBend {
    private var previous:XYZ?,shown:XYZ?
    private var drive:Float=0
    mutating func update(_ input:XYZ,_ dt:Float,_ weak:Bool,_ pull:Float)->XYZ {
        defer {previous=input}
        guard let old=shown,let prior=previous else {shown=input;return input}
        let delta=input-old
        let amount=length(delta)
        // A single bad plane fit has no corroborating displacement.
        let agreement=dot(prior-old,delta)/max(0.00001,amount)
        if amount>0.105 && agreement<0.024 {return old}
        // Measure departure from the held bend, not the last sample.
        // A slow intentional turn accumulates, small oscillations cancel.
        let turn=smooth((min(agreement,amount)-0.048)/0.090)
        drive=max(pull,turn,drive*exp(-dt*14))
        let rate:Float=drive*(weak ? 17:33)
        let step=min(1-exp(-dt*rate),dt*2.4/max(0.00001,amount))
        let value=old+delta*step
        shown=value
        return value
    }
}

struct DisplayGuide {
    private var left=SeatSpring(),right=SeatSpring()
    private var armA=GuideSpring(),armB=GuideSpring()
    private var bendA=CardBend(),bendB=CardBend()
    private var lastSpan:Float?
    private(set) var cardSpan:Float?
    private var travel:Float=0
    private var last:Double = -10
    mutating func update(_ l:PalmContact,_ r:PalmContact,_ curve:SpaceBezier,
                         _ time:Double,_ weakL:Bool,_ weakR:Bool,
                         _ cueL:MotionCue?=nil,_ cueR:MotionCue?=nil,cards:Bool=false)->(PalmContact,PalmContact,SpaceBezier) {
        let elapsed=time-last
        if elapsed>0.27 {self=DisplayGuide()}
        last=time
        let dt=Float(min(0.034,max(0.002,elapsed)))
        let a=left.update(l,dt,weakL,cueL,cards:cards)
        let d=right.update(r,dt,weakR,cueR,cards:cards)
        // Smooth local shape without making the curve lag behind a
        // common translation. Endpoints and mesh always use the same data.
        // Share one stable span between bend, lift and fan pitch. The
        // seats themselves still follow the hands on every frame.
        let u=curve.b-curve.a,v=curve.c-curve.d
        let start,end:XYZ
        if cards {
            let unit=max(0.045,distance(curve.a,curve.d))
            let span=distance(a.point,d.point)
            let speed=abs(span-(lastSpan ?? span))/dt
            lastSpan=span
            let held=cardSpan ?? span
            let pull:Float=elapsed<=0.05 ? smooth((speed-0.12)/0.45):0
            let drift=smooth((abs(span-held)-0.012)/0.023)
            travel=max(pull,drift,travel*exp(-dt*18))
            let width=held+(span-held)*(1-pow(1-travel,dt*60))
            cardSpan=width
            start=bendA.update(u/unit,dt,weakL,pull)*width
            end=bendB.update(v/unit,dt,weakR,pull)*width
        } else {
            start=armA.push(u,dt,weakL ? 32:52,1.2)
            end=armB.push(v,dt,weakR ? 32:52,1.2)
        }
        var b=a.point+start,c=d.point+end
        b.z=max(b.z,0.135);c.z=max(c.z,0.135)
        return (a,d,SpaceBezier(a.point,b,c,d.point))
    }
}
