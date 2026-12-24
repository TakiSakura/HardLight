import CoreVideo
import Foundation
import simd

// The palm normal from a fitted depth plane always faces the camera.
// A signed anatomical measurement survives the transition to the dorsum.
struct WristDrive {
    private var rotor=SpinMomentum()
    private var sample:Float?,anchor:Float=0
    private var last:Double?,observed:Double?
    var speed:Float {rotor.speed}
    var angle:Float {rotor.angle}

    mutating func update(_ hand:Hand?,_ t:Double) {
        let dt=Float(max(0,min(0.5,t-(last ?? t))))
        last=t
        var target:Float?
        defer {rotor.advance(target,dt)}
        guard let h=hand,h.p.count==21,h.z.count==21,h.closed<=2 else {return}
        let axis=h.p[9]-h.wrist
        let length2=length_squared(axis)
        guard length2>22*22 else {return}
        let lateral=V(-axis.y,axis.x)/length2
        // The base of the thumb crosses first. Corroborate it with the
        // knuckle row so flexing just the thumb cannot impart a full turn.
        let row=dot(h.p[5]-h.p[17],lateral)/0.65
        let thumb=dot(h.p[2]-h.wrist,lateral)/0.60
        let signal=1.4*max(-1,min(1,row+0.38*max(-0.68,min(0.68,thumb-row))))
        let gap=t-(observed ?? t)
        observed=t
        guard let old=sample,gap>0,gap<=0.105 else {
            sample=signal;anchor=signal;rotor.interruptStroke()
            return
        }
        let filtered=old+(signal-old)*(1-exp(-Float(gap)*36))
        sample=filtered
        let change=filtered-anchor
        guard abs(change)>0.080 else {return}
        let stroke=change-copysign(0.060,change)
        anchor+=stroke
        // Preserve the stroke sign until the rotor has recognised a return
        // sweep. A slower return can still add momentum to a moving flake.
        let velocity=stroke/max(0.008,Float(gap))
        if abs(velocity)>0.9 {target=velocity}
    }
}

// A single physical flake starts where the two pinches left it. Its centre
// follows the captured hand independently of the free rotational motion.
struct PalmSpin {
    private let seed:SnowSprite
    private let depths:V
    private let caught:Double
    private var palm:SnowPalm
    private var grip=SnowGrip()
    private var radius:Float
    private var unit:Float
    private var xy=SnowEndpoint()
    private var support:V
    private var fit:Float=1
    private var z:Float
    private var last:Double,seen:Double
    private var burst:Double?,fistSince:Double?
    private var frozen=SnowArt()
    private(set) var drive=WristDrive()
    private(set) var phase=SnowPhase.sweep
    private(set) var reference:Float=0
    private(set) var lost=false,finished=false

    init(_ seed:SnowSprite,_ seedZ:V?,_ palm:SnowPalm,_ k:MetricK,_ t:Double) {
        self.seed=seed;self.palm=palm
        depths=seedZ ?? V(repeating:0.72)
        z=(depths.x+depths.y)*0.5
        radius=max(0.04,min(0.19,seed.radius*z/k.fx))
        support=seed.center+V(0,seed.radius);unit=max(28,seed.radius*0.5)
        caught=t;seen=t;last=t
    }

    mutating func step(_ hands:SnowHands,_ k:MetricK,_ t:Double,_ video:CVPixelBuffer?)->Scene {
        if let burst {
            let age=Float(t-burst)
            finished=age>=1.55
            reference=0
            return Scene(video:video,faces:[],ice:frozen.shatter(age).ice)
        }
        let elapsed=t-last
        last=t
        let dt=Float(max(0.001,min(0.06,elapsed)))
        let gap=t-seen
        let hand=palm.follow(hands.refined,t,gap:gap,unit:unit,frame:video,locked:true)
        lost=hand==nil
        if let h=hand {
            seen=t
            unit+=(h.width-unit)*(1-exp(-dt*8))
            // Keep lateral motion anchored to the palm, even when the
            // highest finger changes as the hand turns through edge-on.
            let top=h.p.reduce(h.palm.y) {min($0,$1.y)}
            let clearance=max(12,min(62,0.18*max(unit,distance(h.wrist,h.p[9]))))
            let target=V(h.palm.x,top-clearance)
            support=xy.track(target,t,unit)
            if let i=hands.refined.indices.min(by:{distance(hands.refined[$0].palm,h.palm)<distance(hands.refined[$1].palm,h.palm)}),
               let pose=hands.poses[i] {
                let depth=max(0.18,pose.center.z-min(0.056,radius*0.40))
                let dz=depth-z
                let rate:Float=16+39*smooth((abs(dz)-0.005)/0.040)
                z+=max(-2*dt,min(2*dt,dz*(1-exp(-rate*dt))))
            }
            let closed=grip.closed(h,t)
            if !closed || gap>0.080 {fistSince=nil}
            else if fistSince==nil {fistSince=t}
            drive.update(closed ? nil:h,t)
        } else {
            fistSince=nil
            drive.update(nil,t)
            if gap>1.2 {finished=true;return Scene(video:video,faces:[])}
        }
        if phase == .sweep && abs(drive.speed)>0.65 {phase = .chain}
        let age=Float(t-caught)
        let u=smooth(age/0.32)
        let blend=smooth((age-0.13)/0.19)
        let fade=1-smooth(Float(gap-0.32)/0.88)
        let startZ=(depths.x+depths.y)*0.5
        let depth=startZ+(z-startZ)*u
        reference=depth
        // Keep the drawn size wherever it fits. When the hand reaches
        // the top of the frame, the bottom tip still tracks the same gap.
        let natural=min(radius,depth*0.39)*k.fx/depth
        // A brief lift can limit the available height. Recover gradually
        // so alternating fingers at the top edge don't pump the scale.
        let limit=min(1,max(24,(support.y-16)*0.5)/natural)
        fit=min(limit,fit+(limit-fit)*(1-exp(-dt*5)))
        let heldSize=natural*fit
        let pos=mix(seed.center,support-V(0,heldSize),u)
        let size=seed.radius+(heldSize-seed.radius)*u
        var scene=Scene(video:video,faces:[])
        if blend<1 {
            let spoke=SpinPreview.alignedSpoke(seed.pose.w,smooth(age/0.13))
            var seedSprite=SnowSprite(pos,size,spoke,1,(1-blend)*fade)
            if u==0 {seedSprite=seed}
            let pair=mix(depths,V(repeating:depth),u)
            SpatialSnow.compose([SnowPatch.flat(seedSprite,k,pair.x,pair.y)],k,nil,&scene)
        }
        let flake=SpinPreview.crystal(pos,size,drive.angle,k.fx,k.principal,blend*fade)
        if blend>0 {scene.ice.append(flake)}
        if let fistSince,t-fistSince>=0.16,u==1 {
            frozen=SnowArt(ice:[flake])
            phase = .burst;burst=t
        }
        return scene
    }
}
