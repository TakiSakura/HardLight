import Foundation
import simd

// A polyline of rigid diameters. Its joints bend, but no point inside a
// flake is projected through a curved mesh. Radii are fixed at pickup.
struct DuoArc {
    static let spanFraction:Float=0.58
    let radius:Float
    private let diameters:[Float]
    private let span:Float
    let projectedTips:[V]
    var links:Int {diameters.count-1}
    let endPull:Float

    init(_ seedRadius:Float,_ viewport:V,origin:V?=nil,bodyX:Float?=nil) {
        // Freeze the shoulder estimate at pickup. A centered draw leaves
        // room for the left palm to carry the first flake out to the side.
        // Leave room for the wrists and the finishing pull. Keep the
        // reach fixed once the user has caught the flake.
        let span=viewport.x*Self.spanFraction
        self.span=span
        let count=max(3,min(8,Int(((span/(seedRadius*0.60)-1)/2.4).rounded())))
        let total=Float(2*count+1)
        let inset=(viewport.x-span)*0.5
        let start=min(origin?.x ?? inset,inset)
        let pivot=bodyX.map{max(0.34,min(0.66,($0-start)/span))} ?? 0.5
        let drop=span*0.165*smooth((total-1)/4.6)
        let orbit=SIMD4<Float>(pivot,0.405,span,drop)
        // Perspective sets the rest lengths. Gravity sets the live angles.
        func tip(_ s:Float)->V {
            // Bias the interior samples toward an off-center torso. The
            // end points and the underlying perspective curve stay fixed.
            let u=s/total
            let bias=0.40*(pivot-0.5)*4*u*(1-u)
            let pt=SnowSurface.project(s+total*bias,length:total,orbit:orbit)
            return V(pt.x,pt.y)
        }
        // A steep far edge can make the first spoke shorter than the
        // spacing between two open palms. Reserve a little more of the
        // same arc for pickup, then distribute the remaining intervals.
        let minimum=min(seedRadius*0.60,span*0.14)
        var first:Float=1
        if length(tip(first))<minimum {
            var lo=first,hi=total
            for _ in 0..<16 {
                let mid=(lo+hi)*0.5
                if length(tip(mid))<minimum {lo=mid} else {hi=mid}
            }
            first=hi
        }
        var joint=tip(first)
        radius=length(joint)
        var tips=[joint],lengths=[radius]
        for i in 1...count {
            let end=tip(first+(total-first)*Float(i)/Float(count)),d=end-joint
            tips.append(end)
            lengths.append(length(d))
            joint=end
        }
        projectedTips=tips
        endPull=seedRadius*SnowTrail.endPull

        // Continue along the far side using the filament that used to
        // remain bare on wide pulls. Keep the original rest lengths.
        // Allow more links for small crystals, tapering toward the hand.
        let budget=max(0.12*viewport.x,min(0.14*viewport.x,0.156*viewport.x-endPull))
        let far=lengths[count]
        let additional=max(2,min(4,Int(ceil(budget/(0.90*far)))))
        let mean=budget/Float(additional)
        for i in 0..<additional {
            let u=Float(i)/Float(additional-1)
            lengths.append(min(far,mean*(1.10-0.20*u)))
        }
        diameters=lengths
    }

    // The reel pays out more chain as the hands separate. Model a
    // progressively stiffer pull rather than a rope of fixed length.
    func load(_ reach:Float)->Float {
        let tension=smooth((reach/span-0.41)/0.71)
        let engage=smooth((reach-radius)/(3.3*radius))
        return (0.18+0.82*engage)*(1.78-0.65*tension)
    }

    func row(_ left:V,_ delta:V,_ filteredLoad:Float?=nil,seedRadius:Float?=nil)->SnowArt {
        let radius=seedRadius ?? self.radius
        let reach=length(delta)
        guard reach>radius else {
            return .bloom(left,radius,atan2(delta.y,delta.x),1)
        }
        let direction=delta/reach
        // The short filament should leave the first crystal tangent to it,
        // including on rapid retraction while the load is still settling.
        let contact=smooth((reach-radius)/(1.35*radius))
        let weight=(filteredLoad ?? load(reach))*contact*direction.x/reach
        // For a hanging chain, horizontal tension is constant. Vertical
        // tension decreases by the weight carried at each joint. Measuring
        // mass by visible length assigns half of each rod to each end.
        // Solve for the vertical tension offset, then for payout.
        // The last, bare filament carries tension too. Include it in
        // the solve to keep it tangent to the final crystal as it grows.
        var lengths=[Float](repeating:0,count:diameters.count+1)
        var midpoints=lengths
        var tangents=[V](repeating:.zero,count:lengths.count)
        var count=0
        func solve(_ payout:Float)->V {
            count=0
            var s:Float=0
            for i in lengths.indices {
                let capacity=i==0 ? radius:(i<diameters.count ? diameters[i]:payout)
                let step=min(capacity,payout-s)
                if step<=0 {break}
                lengths[count]=step
                midpoints[count]=s+0.5*step
                count+=1
                s+=step
            }
            // Find the tension offset for which the chain's end point
            // lies on the hand-to-hand ray. The dot product stays positive
            // even for nearly vertical pulls. Never divide by the X span.
            var lo=midpoints[0],hi=midpoints[count-1]
            for _ in 0..<15 {
                let center=(lo+hi)*0.5
                var residual:Float=0
                for i in 0..<count {
                    let m=center-midpoints[i]
                    let y=direction.y+weight*m
                    residual+=lengths[i]*m/sqrt(direction.x*direction.x+y*y)
                }
                if residual>0 {hi=center} else {lo=center}
            }
            let center=(lo+hi)*0.5
            var end=V.zero
            for i in 0..<count {
                let y=direction.y+weight*(center-midpoints[i])
                tangents[i]=normalize(V(direction.x,y))
                end+=tangents[i]*lengths[i]
            }
            return end
        }

        // A straight chain needs at least the chord length. A hanging
        // chain needs a little more. Only the last rod can be incomplete.
        var hi=reach*1.5,lo=reach
        for _ in 0..<21 {
            let mid=(lo+hi)*0.5
            if length(solve(mid))<reach {lo=mid} else {hi=mid}
        }
        let end=solve((lo+hi)*0.5)
        let extra=count>diameters.count ? lengths[diameters.count]:0
        count=min(count,diameters.count)
        // Remove the residual angular error as one rigid rotation.
        let x=normalize(end)
        let rotation=V(dot(x,direction),x.x*direction.y-x.y*direction.x)
        let normal=V(-rotation.y,rotation.x)
        var joint=left
        var art=SnowArt()
        for i in 0..<count {
            let axis=rotation*tangents[i].x+normal*tangents[i].y
            let angle=atan2(axis.y,axis.x)
            if i==0 {
                art.ice.append(SnowSprite(left,radius,angle))
            } else {
                let r=0.5*lengths[i]
                var flake=SnowSprite(joint+axis*r,r,angle,1,1,1,-1)
                // Keep the original finishing gesture at normal reach.
                // Its short pull now also draws the first extra axis.
                let next:Float
                if i+1<count {
                    let full=diameters[i+1]
                    let travel=i+1==projectedTips.count ? min(endPull,full):full
                    next=min(1,lengths[i+1]/travel)
                } else {next=extra/endPull}
                flake.openLink(lengths[i]/diameters[i],next:next)
                art.ice.append(flake)
            }
            joint+=axis*lengths[i]
        }
        if extra>0.001 {
            art.thread=[Face(joint,left+delta,nil,smooth(extra/6))]
        }
        return art
    }
}

// Only the simulated load has inertia. The controls and both end points
// stay attached to the filtered palms during abrupt changes of direction.
private struct DuoLoad {
    private var value:Float=0,velocity:Float=0
    mutating func move(_ target:Float,_ dt:Float)->Float {
        if value==0 {value=target}
        let d=value-target,k:Float=34
        let b=velocity+k*d,e=exp(-k*dt)
        value=target+(d+b*dt)*e
        velocity=(velocity-k*b*dt)*e
        return value
    }
}

struct DuoRig {
    let seed:SnowSprite
    let arc:DuoArc
    private let born:Double
    private var last:Double
    private var leftFilter=SnowEndpoint(),relativeFilter=SnowEndpoint()
    private var load=DuoLoad()
    private var seedAngle:Float?
    private var lastMid:V?
    private var verticalSpeed:Float=0
    private(set) var anchor:V
    private(set) var offset=V.zero
    private(set) var moving=false

    init(_ seed:SnowSprite,_ viewport:V,_ t:Double,bodyX:Float?=nil) {
        self.seed=seed
        arc=DuoArc(seed.radius,viewport,origin:seed.center,bodyX:bodyX)
        anchor=seed.center
        born=t;last=t
    }

    mutating func pose(_ left:V,_ right:V,_ t:Double,_ unit:Float)->SnowArt {
        let dt=Float(max(0.001,min(0.1,t-last)))
        last=t
        let palm=leftFilter.track(left,t,unit)
        let old=offset
        offset=relativeFilter.track(right-left,t,unit)
        moving=distance(offset,old)>4*unit*dt

        // Let the first crystal settle onto the left palm. Use its actual
        // radius in the solve, so a moving right hand never waits on a timer.
        let age=Float(t-born)
        anchor=mix(seed.center,palm,smooth(age/0.19))
        let r=seed.radius+(arc.radius-seed.radius)*smooth(age/0.32)
        let delta=palm+offset-anchor
        let distanceToHand=length(delta)
        let travel=distanceToHand/r
        let heading=atan2(delta.y,max(0.001,delta.x))
        let mid=anchor+delta*0.5
        // A lift temporarily deepens the arc. On release its weight
        // settles without moving the contacts or changing a mature radius.
        let dy=(mid.y-(lastMid ?? mid).y)/(dt*max(unit,1))
        verticalSpeed+=(min(12,max(-12,dy))-verticalSpeed)*(1-exp(-dt*21))
        lastMid=mid
        let lift=0.12*tanh(verticalSpeed/7)*smooth((travel-1.2)/3)
        let gravity=load.move(arc.load(distanceToHand)-lift,dt)
        var art=arc.row(anchor,delta,gravity,seedRadius:r)

        // At short range the hand bearing is noisy and can even reverse.
        // Rotate toward the closest equivalent spoke, easing off inside
        // the palm. Keep the outgoing thread joined at both ends.
        let previous=seedAngle ?? seed.pose.w
        let baseAngle=art.ice.count==1 ? heading:art.ice[0].pose.w
        let difference=(baseAngle-previous).remainder(dividingBy:Float.pi/3)
        let engagement=smooth((travel-0.44)/0.56)
        let gain=engagement*(1-exp(-dt*16))
        let residual=difference*(1-gain)
        if art.ice.count==1 {
            art.ice[0].pose.w=previous+difference*gain
        } else if art.ice.count==2 && art.ice[1].style.x<0.72 {
            let fraction=art.ice[1].style.x
            let adjusted=baseAngle-residual*(1-smooth(fraction/0.72))
            let tip=anchor+V(cos(adjusted),sin(adjusted))*r
            let tail=anchor+delta-tip
            art.ice[0].pose.w=adjusted
            art.ice[1].pose=SIMD4(lowHalf:tip+tail*0.5,highHalf:V(length(tail)*0.5,atan2(tail.y,tail.x)))
        }
        seedAngle=art.ice[0].pose.w
        return art
    }

    // Replay the same stateful pickup, damping and turn as live input.
    // Sampling once at 120 Hz makes the preview independent of redraw rate.
    private static let demo:[SnowArt] = {
        let root=V(340,310)
        let seed=SnowSprite(root,148,-Float.pi/2)
        var rig=DuoRig(seed,V(1280,720),1.7,bodyX:640)
        var frames=[SnowArt]()
        for frame in 0...462 {
            let seconds=1.7+Double(frame)/120
            let t=Float(seconds)
            let spread=smooth((t-1.78)/2.1)-0.32*smooth((t-4)/0.52)+0.32*smooth((t-4.64)/0.72)
            let carry=V(-60,105)*smooth((t-3.58)/0.64)
            let left=root+V(-150,-38)*spread+carry
            let right=root+V(82+738*spread,105*sin(5*spread))+carry
            frames.append(rig.pose(left,right,seconds,75))
        }
        return frames
    }()

    static func preview(_ time:Double)->SnowArt {
        let u=time.truncatingRemainder(dividingBy:7.2)
        if u<1.7 {return SnowArt.preview(time,root:V(340,310))}
        if u>=5.55 {return demo.last!.shatter(Float(u-5.55))}
        return demo[min(demo.count-1,Int(((u-1.7)*120).rounded()))]
    }
}

struct DuoPair {
    let left,right:Hand
    init?(_ hands:[Hand]) {
        guard hands.count==2 else {return nil}
        let a=hands[0],b=hands[1]
        (left,right)=a.wrist.x<b.wrist.x ? (a,b):(b,a)
        guard right.wrist.x-left.wrist.x>0.32*min(a.width,b.width),
              right.palm.x>left.palm.x else {return nil}
    }
}
