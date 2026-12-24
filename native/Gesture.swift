import Foundation
import simd
import CoreVideo
import Vision

struct Face {
    var ab: SIMD4<Float>
    var info: SIMD4<Float>
    init(_ a:V,_ b:V,_ c:V?=nil,_ weight:Float=1) {
        ab=SIMD4(lowHalf:a,highHalf:b); info=SIMD4(lowHalf:c ?? b,highHalf:V(c == nil ? 0:1,weight))
    }
}
func fan(_ apex:V,_ rim:[V])->[Face] {
    (0..<3).map { Face(apex,rim[$0],rim[($0+1)%3],0.74) }
}
func crystal(_ center:V,_ radius:Float,_ spin:Float,_ bank:Float)->[Face] {
    let up=V(sin(bank),-cos(bank)),right=V(-up.y,up.x)
    let rim=(0..<3).map { i -> V in
        let a=spin+Float(i)*2*Float.pi/3
        return center+right*(cos(a)*radius)+up*(sin(a)*radius*0.32)
    }
    return fan(center+up*radius*1.15,rim)+fan(center-up*radius*1.15,rim)
}
func blend(_ from:[Face],_ to:[Face],_ t:Float)->[Face] {
    zip(from,to).map { a,b in
        var f=a
        f.ab += (b.ab-a.ab)*t
        f.info += (b.info-a.info)*t
        return f
    }
}
enum Stage:Int,CaseIterable {
    case pinch,draw,stretch,weave,fold,transfer,hold,done
    var title:String { ["Pinch","Draw","Stretch","Weave","Fold","Seal","Balance","Release"][rawValue] }
    var tip:String { [
        "Pinch both thumbs and index fingers in front of you.",
        "Lift the leading hand. Keep the other pinch low.",
        "Open the lower pinch, then pinch again and bring both tips together.",
        "Pull apart. Spread your thumbs, middle fingers and pinkies.",
        "Roll your wrists inward and overlap your fingers at chest level.",
        "Open the leading palm and slowly withdraw the other hand.",
        "Turn your palm to steer. Close your fist to release.",
        "Pinch both hands to start again."
    ][rawValue] }
}

// Mirrored camera pixels, matching the palm landmarks. The axis points
// from screen left to screen right regardless of Vision's joint labels.
struct ShoulderFrame:Codable {
    let center:V,axis:V,span:Float
}

// One outstanding Vision request at most, with no wait on the camera
// or hand inference queues. Snowflake samples more often for LiDAR fusion.
final class ShoulderGuide {
    private let lock=NSLock()
    private var busy=false
    private var requested = -Double.infinity
    private var sample:(body:ShoulderFrame,time:Double)?
    private var filtered:(body:ShoulderFrame,time:Double)?
    static func center(_ frame:CVPixelBuffer)->Float? {
        measure(frame)?.center.x
    }
    static func measure(_ frame:CVPixelBuffer)->ShoulderFrame? {
        let request=VNDetectHumanBodyPoseRequest()
        let handler=VNImageRequestHandler(cvPixelBuffer:frame,orientation:.upMirrored)
        do {try handler.perform([request])} catch {return nil}
        let w=Float(CVPixelBufferGetWidth(frame)),h=Float(CVPixelBufferGetHeight(frame))
        var best:Float=0,body:ShoulderFrame?
        for pose in request.results ?? [] {
            guard let a=try? pose.recognizedPoint(.leftShoulder),
                  let b=try? pose.recognizedPoint(.rightShoulder),
                  min(a.confidence,b.confidence)>0.35 else {continue}
            let span=abs(Float(a.x-b.x))
            let score=span*min(a.confidence,b.confidence)
            if span>0.07 && score>best {
                let center=V(Float(a.x+b.x)*0.5*w,Float(1-(a.y+b.y)*0.5)*h)
                let delta=V(Float(b.x-a.x)*w,Float(a.y-b.y)*h)
                let width=length(delta)
                guard width.isFinite,width>0 else {continue}
                let axis=(delta.x<0 ? -delta:delta)/width
                body=ShoulderFrame(center:center,axis:axis,span:width)
                best=score
            }
        }
        return body
    }
    func estimate(_ frame:CVPixelBuffer,_ time:Double)->Float? {
        latestFrame(frame,time)?.center.x
    }
    func estimateFrame(_ frame:CVPixelBuffer,_ time:Double)->ShoulderFrame? {
        guard let target=latestFrame(frame,time) else {return nil}
        // Interpolate the low-rate torso observations at the hand rate
        // so a new shoulder sample cannot rotate the entire fan in one step.
        lock.lock()
        defer {lock.unlock()}
        var body=target
        if let old=filtered,time>=old.time,time-old.time<0.32 {
            let a=1-exp(-Float(time-old.time)*12)
            body=ShoulderFrame(center:mix(old.body.center,target.center,a),
                               axis:normalize(mix(old.body.axis,target.axis,a)),
                               span:old.body.span+(target.span-old.body.span)*a)
        }
        filtered=(body,time)
        return body
    }
    func snowFrame(_ frame:CVPixelBuffer,_ time:Double)->ShoulderFrame? {
        latestFrame(frame,time,interval:0.080,ttl:0.150)
    }
    private func latestFrame(_ frame:CVPixelBuffer,_ time:Double,interval:Double=0.32,ttl:Double=1.2)->ShoulderFrame? {
        lock.lock()
        let submit = !busy && time-requested>=interval
        if submit {busy=true;requested=time}
        let latest=sample
        lock.unlock()
        if submit {
            let t=time
            DispatchQueue.global(qos:.utility).async {
                let body=Self.measure(frame)
                self.lock.lock()
                if let body {self.sample=(body,t)}
                self.busy=false
                self.lock.unlock()
            }
        }
        guard let latest,time-latest.time<ttl else {return nil}
        return latest.body
    }
}

struct Gesture {
    private(set) var shoulders=ShoulderGuide()
    private(set) var sampledShoulder:ShoulderFrame?
    var stage=Stage.pinch
    var swap=false
    var mode=Mode.crystal
    var snow=SnowSequence()
    var shapes=[Face]()
    var last=[Hand]()
    private(set) var visible=[Hand]()
    var contacts=[ContactTrack(),ContactTrack()]
    var lastTime:Double = -1
    var entered:Double=0
    var since:Double?
    var opened=false,armed=false
    var seal=[Face]()
    var radius:Float=0
    var anchor=V.zero
    var initial:Float=0
    var roll:Float=0
    var spin:Float=0
    var unit:Float=0
    var lost=false
    mutating func advance(_ next:Stage,_ time:Double) {
        stage=next;entered=time;since=nil
    }
    mutating func stable(_ condition:Bool,_ t:Double,_ delay:Double)->Bool {
        guard condition else {since=nil;return false}
        if since == nil {since=t}
        return t-since! >= delay
    }
    // Crystal's RGB-D tracker supplies stable identities and refined
    // contacts separately from the raw gesture classification signal.
    mutating func update(_ raw:[Hand],_ t:Double,frame:CVPixelBuffer?=nil,
                         tracked:[Hand]?=nil,fastFollow:Float=0,
                         replayShoulder:ShoulderFrame?=nil,replaySize:V?=nil) {
        sampledShoulder=nil
        let single = mode.isPairSnow ? snow.phase == .burst : mode.isSnow ? !snow.requiresPair : (stage == .hold || stage == .transfer)
        let dt=Float(t-lastTime)
        lost=raw.count < (single ? 1:2)
        if lost {
            visible=raw
            if mode.isSnow {
                snow.step(raw,raw,t,frame:frame,mode:mode)
                if snow.phase == .burst || snow.control.bridging ||
                    (mode.isPairSnow && snow.bridgingDuo(t)) {lost=false}
            }
            since=nil
            if dt>0.32 && !single {shapes=[]}
            if dt>0.6 && !single {last=[]}
            return
        }
        var hands=raw
        if tracked==nil,hands.count==2 {
            if last.count==2 && dt<0.6 {
                let direct=distance(hands[0].wrist,last[0].wrist)+distance(hands[1].wrist,last[1].wrist)
                let other=distance(hands[1].wrist,last[0].wrist)+distance(hands[0].wrist,last[1].wrist)
                if other<direct {hands.reverse()}
            } else if single,let owner=last.first {
                if distance(hands[1].wrist,owner.wrist)<distance(hands[0].wrist,owner.wrist) {hands.reverse()}
            } else if (hands[0].palm.x<hands[1].palm.x) != swap { hands.reverse() }
        }
        if dt>0.15 {since=nil}
        // Match identities first. Keep the classifier independent of texture corrections.
        if let tracked,tracked.count==hands.count {
            visible=tracked
        } else {
            visible=hands
            let locked=frame.flatMap { CVPixelBufferLockBaseAddress($0,.readOnly)==kCVReturnSuccess ? $0:nil }
            for i in hands.indices {
                if i>=last.count {contacts[i]=ContactTrack()}
                visible[i]=contacts[i].refine(hands[i],frame:locked,dt:dt)
            }
            if let locked {CVPixelBufferUnlockBaseAddress(locked,.readOnly)}
        }
        for i in hands.indices where i<last.count {hands[i]=hands[i].filtered(last[i],dt:dt)}
        last=hands;lastTime=t
        if mode.isSnow {
            let sampling=mode != .stack && (snow.phase == .draw || snow.phase == .bloom)
            let bodyX=sampling ? (replayShoulder?.center.x ?? frame.flatMap{shoulders.estimate($0,t)}):nil
            let follow=mode == .stack && snow.phase != .pinch && snow.phase != .burst
            let body=follow ? (replayShoulder ?? frame.flatMap{shoulders.estimateFrame($0,t)}):nil
            sampledShoulder=body ?? bodyX.map{ShoulderFrame(center:V($0,0),axis:V(1,0),span:0)}
            let viewport=replaySize ?? frame.map{V(Float(CVPixelBufferGetWidth($0)),Float(CVPixelBufferGetHeight($0)))}
            snow.step(hands,visible,t,bodyX:bodyX,viewport:viewport,frame:frame,mode:mode,shoulders:body)
            return
        }
        let a=hands[0],lead=visible[0]
        if single {
            let age=Float(t-entered)
            let change=atan2(sin(a.angle-initial),cos(a.angle-initial))
            let pitch=clip(change / 1.6 + 0.5)-0.5
            let progress=stage == .transfer ? clip(age/0.55):1
            let target=lead.palm+V(0,-radius*1.32)
            let follow=1-exp(-min(dt,0.1)*(51+102*fastFollow))
            if progress>0.55 || hands.count==1 {
                anchor=mix(anchor,target,follow*progress)
                roll += (pitch-roll)*follow
            }
            spin += min(dt,0.08)*0.31
            var size=radius
            if stage == .transfer {
                if progress==1 && (hands.count==1 || distance(a.palm,hands[1].palm)>unit*2.4 || age>1.6) {
                    advance(.hold,t)
                }
            } else {
                if a.closed<=1 {armed=true}
                let closing=armed && a.closed>=3 && a.gap<1.15
                if stable(closing,t,0.16) {
                    shapes=[];advance(.done,t);last=[];return
                }
                if closing {size *= 1-0.90*clip(Float(t-(since ?? t))/0.16)}
            }
            let solid=crystal(anchor,size,spin+roll*2,roll)
            shapes=progress<1 ? blend(seal,solid,progress*progress*(3-2*progress)):solid
            return
        }
        let support=visible[1]
        let b=hands[1],u=(a.width+b.width)*0.5
        let separation=distance(a.pinch,b.pinch)/u
        let span=distance(a.palm,b.palm)/u
        switch stage {
        case .pinch,.done:
            if stable(a.gap<0.53 && b.gap<0.53,t,0.08) {
                opened=false;armed=false;roll=0;spin=0;unit=u
                advance(.draw,t);shapes=[Face(lead.pinch,support.pinch)]
            }
        case .draw:
            shapes=[Face(lead.pinch,support.pinch)]
            if a.pinch.y-b.pinch.y < -1.18*u && a.gap<0.78 {advance(.stretch,t)}
        case .stretch:
            if b.gap>0.78 {opened=true}
            shapes=opened && b.gap>0.46 ? [Face(lead.pinch,support.p[4],support.p[8])]:[Face(lead.pinch,support.pinch)]
            if stable(opened && separation<1.65 && max(a.gap,b.gap)<0.95,t,0.06) {
                advance(.weave,t)
            }
        case .weave,.fold:
            let mid=(avg(lead.rim)+avg(support.rim))*0.5
            // The two fans share one vertex until a confirmed seal. Wrist
            // rotation and changes in apparent hand size can shorten the span
            // during free motion. Only the seal animation separates the tips.
            shapes=fan(mid,lead.rim)+fan(mid,support.rim)
            if stage == .weave {
                if stable(span>4.0,t,0.08) {
                    advance(.fold,t);unit=u
                }
            } else {
                let overlap=distance(avg(a.rim),avg(b.rim))<u*1.4
                if stable(span<1.85 || (span<2.4 && overlap),t,0.10) {
                    anchor=mid;radius=min(max(u,unit),unit*1.55)*1.47
                    initial=a.angle;seal=shapes;advance(.transfer,t)
                }
            }
        default: break
        }
    }
}

// Depth increases toward the lens. The reference plane follows the fingers
// holding the current surface, then settles at the palm after sealing.
struct FingerSegment {
    var endpoints: SIMD4<Float>
    var profile: SIMD4<Float> // endpoint radii and signed depth relative to the surface
}
extension Gesture {
    var occluders:[FingerSegment] {
        guard !shapes.isEmpty || !snow.art.ice.isEmpty || !snow.art.thread.isEmpty else {return []}
        var segments=[FingerSegment]()
        segments.reserveCapacity(30)
        for h in visible {
            let w=h.width
            let palm=(h.z[5]+h.z[9]+h.z[17])/3
            let grip = mode.isSnow ? snow.phase == .draw : (stage == .draw || stage == .stretch)
            let anchorIDs = grip ? [4,8]:[4,12,20]
            let contact=anchorIDs.map {h.z[$0]}.reduce(0,+)/Float(anchorIDs.count)
            let plane:Float
            switch stage {
            case .hold,.transfer: plane=palm-w*0.17
            case _ where mode.isSnow && !grip: plane=palm-w*0.24
            default: plane=palm*0.32+contact*0.68
            }
            for (finger,tip) in [4,8,12,16,20].enumerated() {
                let radius=w * [Float(0.135),0.111,0.112,0.104,0.089][finger]
                func depth(_ j:Int)->Float {
                    let z=(plane-h.z[j])/w
                    // Allow for the pad in front of a gripping joint.
                    if (mode == .crystal || grip) && j==tip && anchorIDs.contains(tip) && stage != .hold && stage != .transfer && !lost {
                        return max(z,0.015)
                    }
                    return z
                }
                for j in (tip-3)..<tip {
                    let taper=Float(tip-j)
                    let r0=radius*(0.78+0.093*taper)
                    let r1=r0-radius*0.093
                    if max(depth(j),depth(j+1)) < -0.16 {continue}
                    let ends=SIMD4<Float>(lowHalf:h.p[j],highHalf:h.p[j+1])
                    segments.append(FingerSegment(endpoints:ends,profile:SIMD4(r0,r1,depth(j),depth(j+1))))
                }
            }
        }
        return segments
    }
}
