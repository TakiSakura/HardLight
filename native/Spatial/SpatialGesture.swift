import CoreVideo
import Foundation
import simd

// Drive the pitch from the same pair of seats as the endpoints. The seats
// already reject landmark noise. Don't put a second slow spring in series.
struct CardDeal {
    private var time:Double?
    private var count:Float=3
    private var previous:Float=0
    private var reveal:Float=1
    mutating func step(_ span:Float,_ t:Double,rejoining:Bool=false)->CardFan {
        // Ease into the three-card rest pose. A hard clamp makes the
        // middle card change velocity abruptly as the fan starts to open.
        let x=(span-0.308)/0.0415
        let band:Float=2.65
        let ramp=max(0,band+x)
        let target=min(Float(CardFan.limit),3+(x<band ? ramp*ramp/(4*band):x))
        let elapsed=t-(time ?? t)
        defer {time=t;previous=span}
        if rejoining && elapsed>=0.235 {return CardFan(count,reveal:reveal)}
        guard time != nil,elapsed>=0,elapsed<0.235 else {
            count=target;reveal=1
            return CardFan(count)
        }
        let dt=Float(min(1.0/30,elapsed))
        let change=span-previous
        let speed=abs(change)/max(0.004,dt)
        let error=target-count
        // Use measured travel, never extrapolate through a stop or turn.
        // A dropped observation or implausible jump gets a bounded rejoin.
        let valid=elapsed<=0.050 && abs(change)<0.045+5*dt
        let drive:Float=valid ? smooth((speed-0.09)/0.55):0
        let follow=max(drive,smooth((abs(error)-0.065)/0.30))
        let rate:Float=14+235*follow
        let limit=rejoining ? min(1,55*dt):(30+70*drive)*dt
        let delta=max(-limit,min(limit,error*(1-exp(-rate*dt))))
        count+=delta
        if abs(count-target)<0.0005 {count=target}
        // At speed let more than one card share the fade. Keep the fade
        // separate from pitch so the visible row never queues behind it.
        let width=max(1,min(2.6,abs(delta)*0.055/max(dt,0.004)))
        reveal+=(width-reveal)*(1-exp(-dt*(width>reveal ? 45:20)))
        return CardFan(count,reveal:reveal)
    }
}

extension SpaceBezier {
    func cardPath(_ k:MetricK,_ gain:Float,heldSpan:Float?=nil)->SpaceBezier {
        let span=distance(a,d)
        guard span>0.001 else {return self}
        let axis=(d-a)/span
        let middle=(a+d)*0.5
        // Round off the change from proportional to full clearance.
        let gap=min(0.132,span*0.28)
        let blend=max(0,1-abs(span*0.28-0.132)/0.035)
        let inset=gap-0.00875*blend*blend
        let lift=min(0.18,(heldSpan ?? span)*0.34)*min(1.2,gain)
        let room=min(b.y,c.y)+k.principal.y*min(b.z,c.z)/k.fy
        let up=XYZ(0,min(lift,max(0,room-0.07)),0)
        // A shared displacement perpendicular to the palm chord makes
        // the two 3D clearances equal, even with one hand farther away.
        let rise = -up*0.38-normalize(middle)*min(0.048,min(a.z,d.z)*0.18)
        // Scale both components of the palm-to-card vector together.
        let clearanceScale:Float=0.5
        let common=(rise-axis*dot(rise,axis))*clearanceScale
        let offset=axis*(inset*clearanceScale)
        func handle(_ p:XYZ)->XYZ {
            let u=dot(p-a,axis)/span
            return p+common+offset*(1-2*u)-up*0.62
        }
        return SpaceBezier(a+common+offset,handle(b),handle(c),d+common-offset)
    }
}

// A lost hand may return while the old fan is still fading. Preserve
// the opacity outside the mesh cache so repeated gaps never compound it.
private struct CardRecovery {
    private var shown:CardLayout?
    private var start:(layout:CardLayout,time:Double,alpha:Float)?
    private var missing=false
    private(set) var alpha:Float=1
    var joining:Bool {start != nil}

    mutating func update(_ tracker:inout SpatialTracker,_ k:MetricK,_ gain:Float,
                         _ t:Double,_ gap:Double,_ paired:Bool)->Float? {
        let live=paired && tracker.path != nil && !tracker.predicted
        if !live {
            missing=true
            if gap>=0.235 {
                alpha=min(alpha,max(0,1-Float((gap-0.235)/0.215)))
                return nil
            }
        }
        guard let path=tracker.path,let l=tracker.seatL,let r=tracker.seatR else{return nil}
        var target=CardLayout(left:l,right:r,path:path,span:tracker.cardSpan ?? distance(path.a,path.d))
        if live && missing {
            if let shown,gap>=0.065 || alpha<1 {start=(shown,t,alpha)}
            missing=false
        }
        if let source=start {
            let weight=smooth(Float((t-source.time)/0.120))
            if weight>=1 {start=nil;alpha=1}
            else {
                target=source.layout.toward(target,weight)
                alpha=source.alpha+(1-source.alpha)*weight
            }
        }
        shown=target
        tracker.placeCards(target,k,gain,t)
        return live ? target.span:nil
    }
}

/// Both Spatial modes use a single wired RGB-D frame per step. No buffer pointers
/// are retained. Create a new instance on a source or mode change.
struct SpatialGesture {
    var tracker=SpatialTracker()
    var cards=false
    private var dealt:Double?
    private var deal=CardDeal()
    private var recovery=CardRecovery()
    private var fan=CardFan(3)
    private var active:Bool {cards ? dealt != nil:rig != nil}
    private var rig:StackRig?
    private var cache=SnowArt(),template=SnowArt()
    private var seen:Double = -1
    private var confirmed=0
    private var closedSince:Double?,burst:Double?
    private var ready=true
    private(set) var status="Show both open palms."
    var bursting:Bool {burst != nil}

    mutating func step(_ hands:[Hand],_ t:Double,_ frame:CVPixelBuffer?,
                       _ depth:UnsafePointer<Float>,_ k:MetricK,
                       _ confidence:UnsafePointer<UInt8>?,_ gain:Float)->Scene {
        let pair=DuoPair(hands)
        tracker.update(hands,pair,k,depth,confidence,t,gain,cards:cards)
        if cards {
            if !active || bursting {recovery=CardRecovery()}
            if let span=recovery.update(&tracker,k,gain,t,active ? t-seen:0,pair != nil) {
                fan=deal.step(span,t,rejoining:recovery.joining)
            }
        }
        var art=pose(pair,t)
        if cards && recovery.alpha<1 {
            for i in art.ice.indices {art.ice[i].style.y*=recovery.alpha}
        }
        return Scene(video:frame,faces:art.thread,ice:art.ice)
    }

    private mutating func draw(_ art:inout SnowArt,_ time:Double) {
        tracker.draw(&art)
        guard cards,let dealt else{return}
        for i in art.ice.indices {
            let offset=art.ice[i].handoff.x
            let opening=smooth((Float(time-dealt)+0.035-0.09*abs(offset))/0.24)
            let layer=Int(art.ice[i].handoff.y)
            art.ice[i].card(offset,time,opening,layer)
        }
    }

    private mutating func pose(_ pair:DuoPair?,_ t:Double)->SnowArt {
        if let start=burst {
            if t-start<1.5 {return cache.shatter(Float(t-start))}
            burst=nil
            cache=SnowArt()
            template=SnowArt()
            ready=false
            rig=nil
            dealt=nil
            deal=CardDeal()
            confirmed=0
        }
        // Reproject a fresh copy of the scaffold during a short tracking
        // gap. Never apply the perspective or scale twice to cached meshes.
        if tracker.path != nil,pair==nil,active,!template.ice.isEmpty,t-seen<0.235 {
            closedSince=nil
            var extrapolated=template
            draw(&extrapolated,t)
            if tracker.rendered {
                status="Tracking through a brief gap."
                cache=extrapolated
                return cache
            }
        }
        guard let pair,let endpoints=tracker.liveEnds else {
            closedSince=nil
            confirmed=0
            if t-seen<0.235 {
                status="Tracking through a brief gap."
                return cache
            }
            status="Show both palms and wrists."
            if t-seen>0.45 {
                rig=nil
                dealt=nil
                deal=CardDeal()
                cache=SnowArt()
                template=SnowArt()
            }
            if cards {return cache}
            var fade=cache
            let opacity=max(0,1-Float(t-seen-0.235)/0.215)
            for i in fade.ice.indices {fade.ice[i].style.y*=opacity}
            return fade
        }
        let left=pair.left,right=pair.right,unit=(left.width+right.width)/2
        if left.closed<=1 && right.closed<=1 {ready=true}
        guard ready else {status="Open both hands to restart.";return SnowArt()}
        if !active {
            guard left.closed<=2,right.closed<=2,distance(left.palm,right.palm)>unit*1.25 else {
                confirmed=0
                status="Open both hands and pull apart."
                return SnowArt()
            }
            confirmed+=1
            guard confirmed>=3 else{return SnowArt()}
            if cards {dealt=t}
            else {rig=StackRig(SnowSprite(left.palm,185,-Float.pi/2),V(1920,1440),t)}
        }
        seen=t
        if right.closed==4 && left.closed<=1 && cache.ice.count>=(cards ? 3:4) &&
           !tracker.edge && !tracker.predicted && !tracker.reversed {
            if let start=closedSince {
                if t-start>0.15 {
                    burst=t
                    closedSince=nil
                    status="Shatter"
                    return cache.shatter(0)
                }
            } else {closedSince=t}
        } else {closedSince=nil}
        if cards {
            template=SnowArt()
            for i in 0..<fan.count {
                let slot=fan.slot(i)
                let p=endpoints.0+(endpoints.1-endpoints.0)*slot.fraction
                var plate=SnowSprite(p,1,0,1,slot.opacity,1,4)
                plate.handoff.x=2*slot.fraction-1
                plate.handoff.y=Float(slot.layer)
                template.ice.append(plate)
            }
        } else {
            template=rig!.pose(endpoints.0,endpoints.1,t,unit)
        }
        var drawn=template
        draw(&drawn,t)
        cache=drawn
        status="Turn your palms. Close your right fist to shatter."
        return cache
    }
}
