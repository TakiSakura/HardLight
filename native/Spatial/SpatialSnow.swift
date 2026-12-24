import CoreVideo
import Foundation
import simd

/// One complete Snowflake session. Nothing here opens the RGB camera or
/// passes an image to the RGB Stack pipeline.
struct SpatialSnow {
    private var shoulders=ShoulderGuide()
    private(set) var sampledShoulder:ShoulderFrame?
    private var torso=SnowBodyTracker()
    private var hands=SnowHands()
    private var sequence=SnowSequence()
    private var orbit:SnowOrbit?
    private var projection:MetricK?
    private var patches=[SnowPatch]()
    private var seedZ:V?
    private var pickup:Float?
    private var burstTime:Double?
    private var seen:Double = -10
    private var stamp:Double = -10
    private(set) var body:SnowBody?
    private(set) var reference:Float=0
    private(set) var controls=[XYZ]()
    private(set) var lost=false
    private var spinner:PalmSpin?
    var phase:SnowPhase {spinner?.phase ?? sequence.phase}
    var spinSpeed:Float {spinner?.drive.speed ?? 0}
    var spinAngle:Float {spinner?.drive.angle ?? 0}
    var measuredJoints:Int {hands.measuredJoints}
    var count:Int {hands.raw.count}
    var shield:[Float]? {hands.shield}
    var transitioning:Bool {orbit?.transitioning ?? false}
    var progress:Float {orbit?.progress ?? 0}
    var travel:Float {orbit?.travel ?? 0}
    var status:String {spinner?.phase == .chain ? "Spin":orbit != nil ? "Fixed":body==nil ? "Hold":"Torso"}
    var guide:[XYZ] {phase == .chain ? orbit?.guide ?? []:[]}

    private func controller(_ k:MetricK)->XYZ? {
        let center=sequence.control.position
        guard let i=hands.refined.indices.min(by:{
            distance(hands.refined[$0].palm,center)<distance(hands.refined[$1].palm,center)
        }),distance(hands.refined[i].palm,center)<0.85*hands.refined[i].width,
              let pose=hands.poses[i] else {return nil}
        return k.unproject(center,max(0.14,pose.center.z-0.018))
    }

    mutating func step(_ observations:[Hand],_ t:Double,_ video:CVPixelBuffer?,
                       _ map:UnsafePointer<Float>,_ k:MetricK,_ q:UnsafePointer<UInt8>?,
                       _ options:SpatialOptions,shoulderSample:ShoulderFrame?=nil)->Scene {
        if t<stamp || t-stamp>0.50 {self=SpatialSnow()}
        let dt=Float(min(0.08,max(0.001,t-stamp)))
        stamp=t
        hands.update(observations,t,video,k,map,q,options.rapid)
        // Once calibrated, neither a moving shoulder nor a replacement
        // body observation can move the geometry or pause the gesture.
        sampledShoulder=nil
        if options.mode != .spin && orbit==nil {
            let shoulder=shoulderSample ?? video.flatMap{shoulders.snowFrame($0,t)}
            sampledShoulder=shoulder
            body=torso.update(shoulder,hands.refined,k,map,q,t)
        }
        let was=phase
        if spinner==nil {
            sequence.step(hands.raw,hands.refined,t,viewport:V(1920,1440),frame:video,mode:options.mode,metric:true)
            if options.mode == .spin,sequence.phase == .sweep,let seed=sequence.art.ice.first {
                spinner=PalmSpin(seed,seedZ,sequence.control,k,t)
            }
        }
        if var held=spinner {
            let scene=held.step(hands,k,t,video)
            if held.finished {
                self=SpatialSnow()
            } else {
                spinner=held
                lost=held.lost
                reference=held.reference
            }
            return scene
        }
        if phase == .pinch {
            if orbit != nil {torso=SnowBodyTracker();body=nil}
            patches=[];orbit=nil;projection=nil;pickup=nil;seedZ=nil;burstTime=nil;controls=[]
            reference=0;lost=count<2
            return Scene(video:video,faces:[])
        }
        let art=sequence.art
        var scene=Scene(video:video,faces:[])
        reference=0
        lost=count<(sequence.requiresPair ? 2:1) && phase != .burst
        if phase == .draw || phase == .bloom {
            if count==2,hands.raw.allSatisfy({$0.gap<=0.76}),
               let a=hands.pinchZ[0],let b=hands.pinchZ[1] {
                let target=V(a,b)-0.009
                let old=seedZ ?? target
                seedZ=mix(old,target,1-exp(-dt*(24+58*smooth((distance(old,target)-0.005)/0.045))))
            }
            scene.faces=art.thread
            if let z=seedZ {
                reference=(z.x+z.y)/2
                scene.facetDepth=art.thread.map{_ in SIMD4(z.x,z.y,z.y,1)}
            }
        }
        if phase == .sweep {
            if let p=controller(k),pickup==nil {pickup=p.z}
            if let z=pickup {
                let pair=V(repeating:z)
                seedZ=mix(seedZ ?? pair,pair,1-exp(-dt*22))
            }
        }
        if phase == .draw || phase == .bloom || phase == .sweep {
            patches=[]
            if let seed=art.ice.first {
                if let z=seedZ {
                    patches=[SnowPatch.flat(seed,k,z.x,z.y)]
                    reference=(z.x+z.y)*0.5
                } else {scene.ice=art.ice}
            }
        }
        if phase == .chain {
            let control=controller(k)
            if orbit==nil,let body,let seed=art.ice.first,
               let z=pickup ?? seedZ.map({($0.x+$0.y)*0.5}) ?? control?.z {
                projection=k
                orbit=SnowOrbit(seed,k,body,z,sequence.metricEntry,t,sweep:seedZ ?? V(repeating:z))
            }
            // Once acquired, a missing LiDAR patch must not stall the
            // horizontal pull. The gesture still validates hand identity.
            let palm=sequence.control.position
            let tracked=hands.refined.contains{distance($0.palm,palm)<0.85*$0.width}
            if tracked {seen=t}
            lost = !tracked && t-seen>0.10
            if var row=orbit,let projection {
                patches=row.row(sequence.metricPull && tracked ? palm.x:nil,projection,t)
                sequence.metricLocked=row.locked
                sequence.metricReady=row.ready && tracked
                controls=row.diagram
                orbit=row
            } else {sequence.metricReady=false}
        }
        if phase == .burst {
            if was != .burst {burstTime=t}
            controls=[]
        }
        let age:Float?=phase == .burst ? Float(t-(burstTime ?? t)):nil
        if let z=Self.compose(patches,projection ?? k,age,&scene,axis:orbit?.axis) {reference=z}
        return scene
    }

    // The camera-free demonstration and the live gesture share the same
    // fragment wave, strip ordering and mesh upload.
    @discardableResult
    static func compose(_ patches:[SnowPatch],_ k:MetricK,_ age:Float?,_ scene:inout Scene,
                        axis:SnowPatch?=nil)->Float? {
        var visible=patches
        // The live filament uses the same depth pass as the ice. It is
        // never a link, a source of shatter particles or a depth anchor.
        if age==nil,let axis {visible.append(axis)}
        var chips=[SnowSprite]()
        if let age {
            var debris=SnowArt()
            for i in patches.indices {
                var item=patches[i].flake
                item.pose.z*=max(0.01,item.style.x)
                item.style.x=1
                item.surface = .zero
                debris.ice.append(item)
                let delay=0.018*Float(patches.count-1-i)
                visible[i].flake.style.y*=1-smooth((age-delay)/0.075)
            }
            if let last=patches.last {debris.thread=[Face(last.flake.center,k.project(last.tail))]}
            chips=debris.shatter(age,fragmentsOnly:true).ice
            visible.removeAll{$0.flake.style.y<=0.001}
        }
        if !visible.isEmpty {
            // Alpha composite far to near. The physical reveal order stays
            // untouched in patches for retraction and the shatter wave.
            for patch in visible.sorted(by:{$0.center.z>$1.center.z}) {
                scene.ice.append(patch.flake)
                scene.snowMesh.append(contentsOf:patch.mesh)
            }
        }
        scene.ice.append(contentsOf:chips)
        return visible.first?.center.z
    }
}
