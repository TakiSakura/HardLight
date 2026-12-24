import Foundation
import simd

// Shared input contract. Both layouts consume the same tracked palm pair,
// including the short visual bridge and the verified right-fist gesture.
protocol PalmRig {
    var entryRadius:Float {get}
    var offset:V {get}
    var moving:Bool {get}
    mutating func steer(_ pair:DuoPair,_ shoulders:ShoulderFrame?,_ t:Double)
    mutating func pose(_ left:V,_ right:V,_ t:Double,_ unit:Float)->SnowArt
}

extension DuoRig:PalmRig {
    mutating func steer(_ pair:DuoPair,_ shoulders:ShoulderFrame?,_ t:Double) {}
    var entryRadius:Float {arc.radius}
}

// The two end cards are persistent. A new interior card starts behind
// the right one. The regular pitch never pauses at integer crossings.
struct CardFan {
    static let limit=18
    let intervals:Float
    private let reveal:Float
    var count:Int {Int(ceil(intervals))+1}
    init(_ desired:Float,reveal:Float=1) {
        intervals=max(2,min(Float(Self.limit-1),desired-1))
        self.reveal=max(1,reveal)
    }
    func slot(_ i:Int)->(fraction:Float,opacity:Float,layer:Int) {
        if i==0 {return (0,1,0)}
        if i==count-1 {return (1,1,1)}
        let entry=intervals-Float(i)
        let t=clip(entry/min(Float(i),reveal))
        let fade=t*t*t*(10+t*(6*t-15))
        if entry>=1 {return (Float(i)/intervals,clip(fade),i+1)}
        // Match zero velocity at birth, then join the existing row
        // with a matching first derivative. Reversing retraces the path.
        let lead=entry*entry*(2-entry)
        return (1-lead/intervals,clip(fade),i+1)
    }
}

extension SnowSprite {
    var isCard:Bool {style.w==4}
    var isPlate:Bool {style.w==3 || isCard}

    // PalmContact.place already aligns the long edge to the fingers.
    // The slot controls the light phase, never the card's heading.
    mutating func card(_ offset:Float,_ time:Double,_ opening:Float=1,_ index:Int=0) {
        style.w=4
        style.y*=opening
        let scale:Float=1.58*(0.74+0.26*opening)
        pose.z*=scale
        surface.z*=scale
        orbit.w=Float(time.truncatingRemainder(dividingBy:6))*(Float.pi/3)-offset*0.63
        handoff.y=Float(index)
    }

    // Stack vertices are built in the crystal's own coordinate system.
    // The shader rotates a solid mesh before dividing by camera depth.
    mutating func plate(axis:V,tilt:Float,radiusOverFocal:Float,principal:V) {
        style.w=3
        style.z=tilt
        surface=SIMD4(lowHalf:axis,highHalf:V(radiusOverFocal,0))
        orbit=SIMD4(lowHalf:center-principal,highHalf:.zero)
    }
}

extension SnowArt {
    mutating func preparePlate() {
        if !thread.isEmpty {thread[0].info.z = -1}
        guard let first=ice.first else {return}
        ice[0].plate(axis:V(1,0),tilt:0,radiusOverFocal:0,principal:first.center)
    }
}

// The longitudinal palm direction measures splay. Rotation about that
// direction changes the visible face without opening the arch.
struct PalmReading {
    let angle,face,scale:Float
    init?(_ hand:Hand,_ horizontal:V) {
        let p=hand.p
        let wrist=hand.wrist
        let knuckles=avg([p[5],p[9],p[13],p[17]])-wrist
        let joints=avg([p[6],p[10],p[14],p[18]])-wrist
        let tips=avg([p[8],p[12],p[16],p[20]])-wrist
        let size=length(knuckles)
        guard hand.closed<=1,size>hand.width*0.42,length(joints)>size*0.70,
              length(tips)>size*0.75 else {return nil}
        let along=0.37*normalize(knuckles)+0.46*normalize(joints)+0.17*normalize(tips)
        guard length(along)>0.70 else {return nil}
        let up=V(horizontal.y,-horizontal.x)
        // Fold the vertical component to avoid a +/- pi jump if two
        // downward-pointing palms pass through the same direction.
        angle=atan2(dot(along,horizontal),abs(dot(along,up)))
        let across=p[5]-p[17]
        // The landmark model reports relative Z in crop pixels. Its depth
        // estimate gets noisy on edge-on palms. Favor projected width there.
        let z=hand.z
        let dz:Float=z.count>17 ? (z[5]+z[9]+z[13]+z[17])*0.25-z[0]:0
        let a=SIMD3<Float>(knuckles.x,knuckles.y,dz)
        let b=SIMD3<Float>(across.x,across.y,z.count>17 ? z[5]-z[17]:0)
        let normal=cross(a,b)
        let width=abs(dot(across,V(-along.y,along.x)))/size
        let projected=smooth((width-0.27)/0.32)
        var front=projected
        if z.count>17 && length(normal).isFinite && length(normal)>0.16*size*size {
            let cosine=abs(normal.z)/length(normal)
            front=0.78*projected+0.22*smooth((cosine-0.48)/0.50)
        }
        face=front
        scale=size.isFinite && dz.isFinite ? min(length(a),1.16*size):size
    }
}

struct StackBend {
    var left:Float=0,right:Float=0,depth:Float=0.32
    var amount:Float {(left+right)*0.5}

    static func measure(_ pair:DuoPair,_ shoulders:ShoulderFrame?)->StackBend? {
        let horizontal=shoulders?.axis ?? V(1,0)
        guard let a=PalmReading(pair.left,horizontal),let b=PalmReading(pair.right,horizontal) else {return nil}
        // Suppress common roll. Two parallel hands can lean together.
        // The small neutral zone covers normal differences in wrist angle.
        let halfOpen=(b.angle-a.angle)*0.5
        let diverging=smooth((halfOpen-0.105)/0.20)
        let left=diverging*smooth((-a.angle-0.105)/0.70)
        let right=diverging*smooth((b.angle-0.105)/0.70)
        let mean=(left+right)*0.5
        // Monocular depth is a cue, not a metric distance. Ignore small
        // differences in hand size, then bound the remaining parallax.
        let ratio=log(a.scale/b.scale)
        let parallax=tanh(2.3*ratio)*smooth((abs(ratio)-0.05)/0.13)
        var offset:Float=0
        if let body=shoulders {
            let center=(pair.left.palm+pair.right.palm)*0.5-body.center
            offset=0.16*tanh(dot(center,horizontal)/max(1,body.span))
        }
        let view=(0.16+0.11*(a.face+b.face))*(1-0.82*mean-0.28*abs(left-right))
        let depth=max(-0.62,min(0.62,view+offset+0.36*parallax))
        return StackBend(left:left,right:right,depth:depth)
    }

    mutating func approach(_ target:StackBend,_ dt:Float) {
        func damp(_ current:Float,_ goal:Float,_ rate:Float)->Float {
            let d=goal-current
            let k=rate+16*smooth((abs(d)-0.10)/0.40)
            return current+d*(1-exp(-k*dt))
        }
        left=damp(left,target.left,14)
        right=damp(right,target.right,14)
        depth=damp(depth,target.depth,13)
    }
}

// A chord with a direction in the image and a shared depth slope. The
// center plate normal follows that 3D chord. Both outer sides articulate
// independently about the chord, even when the high point moves off center.
private struct StackArch {
    let axis,up,mid:V
    let halfSpan,rise,skew,focal:Float
    let bend:StackBend
    let fan:Float

    init(_ left:V,_ direction:V,_ distance:Float,_ viewport:V,_ radius:Float,_ input:StackBend) {
        axis=direction
        up=V(direction.y,-direction.x)
        halfSpan=0.5*distance
        mid=left+direction*halfSpan
        bend=input
        let spread=smooth(distance/(0.88*viewport.x))
        let height=distance*clip(direction.x)*(0.119+0.066*spread)*input.amount
        // A cubic arch shifts the crest toward the more open palm.
        skew=0.81*(input.right-input.left)
        let room=max(0,mid.y-radius*0.95)
        rise=height*min(1,room/max(1,height*(1+0.18*abs(skew))+0.26*radius))
        focal=viewport.x*(6.8-4.7*input.amount)
        fan=0.36+0.15*spread
    }

    func plate(_ u:Float,_ radius:Float,_ growth:Float,_ roll:Float,
               pickup:Float=1)->SnowSprite {
        let shape=(1-u*u)*(1+skew*u)
        let x=halfSpan*u
        let relative=axis*x+up*(rise*shape)
        // Invert the camera projection for a plane with slope bend.depth.
        // The extra depth vanishes at both hands. Thus the world endpoints
        // still define exactly the normal used at u=0, even on a skewed arc.
        let recess=0.5*halfSpan*tan(fan)*bend.amount*shape
        let zoom=(focal-recess)/(focal-bend.depth*x)
        let side=u<0 ? bend.left:bend.right
        let pitch=4*rise/(max(1,halfSpan)*(1+bend.amount))
        let slope=axis-up*(u*side*pitch)
        let yaw=atan2(1,bend.depth)-fan*u*side
        let tilt=pickup==1 ? yaw:Float.pi+(yaw-Float.pi)*pickup
        let r=radius/zoom
        var plate=SnowSprite(mid+relative,r,roll,growth,smooth(growth/0.22))
        plate.plate(axis:normalize(slope),tilt:tilt,radiusOverFocal:r/focal,principal:mid)
        plate.orbit.z=zoom-1
        return plate
    }
}

struct StackRig:PalmRig {
    let seed:SnowSprite
    let entryRadius:Float
    private let size:Float,pitch:Float
    private let viewport:V
    private let born:Double
    private var last:Double
    private var leftFilter=SnowEndpoint(),relativeFilter=SnowEndpoint()
    private(set) var offset=V.zero
    private(set) var moving=false
    private var bend=StackBend()
    private var lastSteer:Double?
    mutating func steer(_ pair:DuoPair,_ shoulders:ShoulderFrame?,_ t:Double) {
        guard let target=StackBend.measure(pair,shoulders) else {return}
        if let lastSteer {
            bend.approach(target,Float(max(0,min(0.05,t-lastSteer))))
        } else {bend=target}
        lastSteer=t
    }
    private var pickupHeading:Float?
    private var heading:Float=0,turn:Float=0

    init(_ seed:SnowSprite,_ viewport:V,_ time:Double) {
        self.seed=seed
        last=time;born=time
        size=min(viewport.y*0.118,max(viewport.y*0.073,seed.radius*0.61))
        pitch=0.74*size
        entryRadius=max(seed.radius*0.68,pitch)
        self.viewport=viewport
    }

    mutating func pose(_ left:V,_ right:V,_ t:Double,_ unit:Float)->SnowArt {
        let dt=Float(min(0.10,max(0.001,t-last)))
        last=t
        let old=offset
        let palm=leftFilter.track(left,t,unit)
        offset=relativeFilter.track(right-left,t,unit)
        moving=distance(old,offset)>4*unit*dt
        // A palm can already be at the edge on its first open frame.
        // Hand off the seed gradually even in that case.
        let age=Float(t-born)
        let reach=length(offset)*smooth(age/0.25)
        let anchor=mix(seed.center,palm,smooth(age/0.18))
        let bearing=atan2(offset.y,max(0.001,offset.x))
        let align=smooth((reach/entryRadius-0.40)/0.60)
        heading+=(bearing-heading)*align
        if pickupHeading==nil && align>0 {pickupHeading=bearing;heading=bearing}
        // The seed keeps its turn on retraction. Its first turn approaches
        // the left side from the back to avoid flipping through the edge.
        turn=max(turn,smooth((reach/entryRadius-0.36)/0.64))
        let initial=pickupHeading ?? heading
        let axis=V(cos(heading),sin(heading))
        let twist=(seed.pose.w-initial+Float.pi/2).remainder(dividingBy:Float.pi/3)
        let roll = -Float.pi/2-twist*(1-turn)
        // A collapsed pair has no bearing. Retain a short virtual chord
        // so the last remaining flake keeps a stable tangent.
        let arch=StackArch(anchor,axis,max(reach,entryRadius*0.40*turn),viewport,size,bend)
        let rootRadius=seed.radius+(size-seed.radius)*turn
        var first=arch.plate(-1,rootRadius,1,roll,pickup:turn)
        if turn<1 {
            let tangent=atan2(first.surface.y,first.surface.x)
            first.pose.w+=(tangent-initial)*(1-turn)
        }
        var art=SnowArt(ice:[first])
        guard reach>entryRadius else {return art}

        // Always reserve the middle, independent of the number of crystals.
        // A continuous slot coordinate keeps existing pairs in motion
        // without redistributing the row when another pair first appears.
        let travel=(reach-entryRadius)/pitch
        let slots=arch.halfSpan/pitch
        let pairs=min(19,Int(slots))
        var rightSide=[SnowSprite]()
        for j in (0..<pairs).reversed() {
            let index=Float(j+1)
            let phase=slots-index
            let growth=smooth((phase-0.04)/0.82)*smooth((travel-0.32)/1.20)
            guard growth>0.0001 else {continue}
            // Gradually move from equal spacing to wider outer slots.
            let s=(index-0.46*(1-smooth(phase/1.12)))/slots
            let u=s*(1-0.34*bend.amount*(1-s))
            art.ice.append(arch.plate(-u,size,growth,-Float.pi/2))
            rightSide.append(arch.plate(u,size,growth,-Float.pi/2))
        }
        art.ice.append(arch.plate(0,size,smooth(travel/0.98),-Float.pi/2))
        art.ice.append(contentsOf:rightSide.reversed())
        art.ice.append(arch.plate(1,size,smooth(travel/1.49),-Float.pi/2))
        return art
    }

    // Use the actual pinching and two-palm layout code in camera-free mode.
    private static let root=V(210,379)
    private static let radius:Float=124
    static func preview(_ time:Double)->SnowArt {
        let t=Float(time.truncatingRemainder(dividingBy:7.2))
        if t<1.5 {
            let ray=V(0,-radius*smooth(t/1.30))
            var art=SnowArt.draw(root+ray,root-ray,radius/2)
            art.preparePlate()
            return art
        }
        if t>=5.60 {return demo.last!.shatter(t-5.60)}
        return demo[min(demo.count-1,Int(((t-1.5)*120).rounded()))]
    }
    private static let demo:[SnowArt] = {
        let seed=SnowSprite(root,radius,-Float.pi/2)
        var rig=StackRig(seed,V(1280,720),1.50)
        return (0...492).map{ frame in
            let t=Float(frame)/120
            let spread=smooth(t/1.23)
            let lift=0.58*smooth((t-2.98)/0.94)
            let left=root+V(-55,64)*spread+V(0,131)*lift
            let right=root+V(36+900*spread,64*spread-170*lift)
            // Demonstrate parallel palms, both palms opening, then a
            // one-sided turn and a return to parallel palms on a tilted chord.
            let a=smooth((t-1.41)/0.72)-smooth((t-3.29)/0.65)
            let b=smooth((t-1.48)/0.70)-smooth((t-2.39)/0.57)
            rig.bend=StackBend(left:a,right:b,depth:0.29-0.12*(a+b)-0.08*abs(a-b))
            return rig.pose(left,right,1.50+Double(frame)/120,62)
        }
    }()
}
