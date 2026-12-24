import Foundation
import QuartzCore
import CoreImage
import Metal

struct SpatialOptions:Equatable {
    var mode=Mode.spatial
    var swapped=false
    var size=125
    var arc:Float=1
    var occlude=true
    var rapid=true
}

// The RGB image, depth, calibration and tracking state always belong to
// the same capture. No pointer into the USB packet escapes withUnsafeBytes.
struct SpatialFrame {
    var scene:Scene
    let packet:Data
    let shield:[Float]?
    let z:Float
    let controls:[XYZ]
    let pose:String
    let stage:Int
    let hands:Int
    let masked:Bool
    var snowPhase:SnowPhase?
    var spin=false
    var spinSpeed:Float=0,spinAngle:Float=0
    var snowTravel:Float=0
    var snowGuide:[XYZ]=[]
    var snowProgress:Float=0
    var snowTransition=false
    var cards=false
    var captureTime:Double=0
    var crystalStage:Stage?
    var lost=false
    var measuredJoints=0
    var filtered:CrystalSurface?
    var foldProfile:[UInt8]?
    var observations=[Hand]()
    var shoulder:ShoulderFrame?
    var timing:FrameTime?
    func upload(to renderer:Renderer) {
        guard masked else {renderer.updateOcclusion(nil,nil,0);return}
        if let filtered {
            filtered.z.withUnsafeBufferPointer { z in
                filtered.q.withUnsafeBufferPointer { q in
                    renderer.updateOcclusion(z.baseAddress,q.baseAddress,self.z,shield,foldProfile)
                }
            }
            return
        }
        packet.withUnsafeBytes { raw in
            let depth=raw.baseAddress!.advanced(by:raw.count-SpatialDecoder.depthBytes).assumingMemoryBound(to:Float.self)
            let q=raw.baseAddress!.advanced(by:raw.count-256*192).assumingMemoryBound(to:UInt8.self)
            renderer.updateOcclusion(depth,q[0]==255 ? nil:q,z,shield)
        }
    }
}

final class SpatialDecoder {
    static let width=1920,height=1440
    static let rgbBytes=width*height*3/2
    static let calibration=rgbBytes+256*192*4
    static let bytes=calibration+16+256*192
    static let depthBytes=bytes-rgbBytes
    private let model:Tracker
    private var solver=SpatialSolver()
    private let yuv:CVPixelBuffer
    private let pool:CVPixelBufferPool
    var options=SpatialOptions()
    init(_ device:MTLDevice,_ resources:URL)throws {
        model=try Tracker(device:device,url:resources.appendingPathComponent("Landmarks.mlmodelc"))
        let attributes=[kCVPixelBufferMetalCompatibilityKey:true,kCVPixelBufferIOSurfacePropertiesKey:[:] as NSDictionary] as CFDictionary
        var raw:CVPixelBuffer?
        guard CVPixelBufferCreate(nil,Self.width,Self.height,kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,attributes,&raw)==kCVReturnSuccess, let raw else{throw StartError.unsupported}
        yuv=raw
        // Each outstanding scene keeps its own buffer until the GPU releases it.
        let opts=[kCVPixelBufferWidthKey:Self.width,kCVPixelBufferHeightKey:Self.height,
                  kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_32BGRA,
                  kCVPixelBufferMetalCompatibilityKey:true,kCVPixelBufferIOSurfacePropertiesKey:[:] as NSDictionary] as CFDictionary
        var newPool:CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil,nil,opts,&newPool)==kCVReturnSuccess,let newPool else{throw StartError.unsupported}
        pool=newPool
    }
    func reset(){
        model.previous=[]
        solver=SpatialSolver(options)
    }
    private func convert(_ p:UnsafeRawPointer)throws->CVPixelBuffer {
        guard CVPixelBufferLockBaseAddress(yuv,[])==kCVReturnSuccess else{throw StartError.unsupported}
        for i in 0..<2 {
            let dst=CVPixelBufferGetBaseAddressOfPlane(yuv,i)!
            let stride=CVPixelBufferGetBytesPerRowOfPlane(yuv,i)
            let src=p.advanced(by:i*Self.width*Self.height)
            let rows=Self.height>>i
            if stride==Self.width {memcpy(dst,src,rows*stride)}
            else {for y in 0..<rows {memcpy(dst.advanced(by:y*stride),src.advanced(by:y*Self.width),Self.width)}}
        }
        CVPixelBufferUnlockBaseAddress(yuv,[])
        var output:CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&output)==kCVReturnSuccess,let output else{throw StartError.unsupported}
        model.context.render(CIImage(cvPixelBuffer:yuv),to:output)
        return output
    }
    func decode(_ data:Data,_ t:Double,_ stamp:FrameTime)throws->SpatialFrame {
        guard data.count==Self.bytes,t.isFinite else {throw StartError.unsupported}
        let video=try data.withUnsafeBytes {try convert($0.baseAddress!)}
        var trace=stamp
        trace.inference=CACurrentMediaTime()
        let hands=try model.track(video,duoTime:t)
        trace.tracked=CACurrentMediaTime()
        var result=try solver.solve(data,t,hands,video,options)
        trace.solved=CACurrentMediaTime()
        result.timing=trace
        return result
    }
}

// Shared by the live decoder and offline replay. The latter has only the
// optical depth, calibration and confidence tail, never camera pixels.
final class SpatialSolver {
    private var gesture=SpatialGesture()
    private var snow=SpatialSnow()
    private var crystal=CrystalTracking()
    private var stability=CrystalStability()
    private var shield=HandShield()
    init(_ options:SpatialOptions=SpatialOptions()) {
        crystal=CrystalTracking(swap:options.swapped)
    }
    func solve(_ data:Data,_ t:Double,_ hands:[Hand],_ video:CVPixelBuffer?,
               _ options:SpatialOptions,_ shoulder:ShoulderFrame?=nil)throws->SpatialFrame {
        guard data.count==SpatialDecoder.bytes || data.count==SpatialDecoder.depthBytes,
              t.isFinite else {throw StartError.unsupported}
        var result=try data.withUnsafeBytes { raw -> SpatialFrame in
            let p=raw.baseAddress!.advanced(by:raw.count-SpatialDecoder.depthBytes)
            let intrinsics=p.advanced(by:256*192*4).loadUnaligned(as:SIMD4<Float>.self)
            guard let k=MetricK(intrinsics) else {throw StartError.unsupported}
            let map=p.assumingMemoryBound(to:Float.self)
            let q=p.advanced(by:256*192*4+16).assumingMemoryBound(to:UInt8.self)
            if options.mode == .snow || options.mode == .spin {
                let surface=stability.update(map,q[0]==255 ? nil:q,t)
                let scene=surface.z.withUnsafeBufferPointer { zs in
                    surface.q.withUnsafeBufferPointer { qs in
                        snow.step(hands,t,video,zs.baseAddress!,k,qs.baseAddress,options,shoulderSample:shoulder)
                    }
                }
                let masked=options.occlude && snow.reference>0
                let mask=stability.hand(masked ? snow.shield:nil)
                return SpatialFrame(scene:scene,packet:data,shield:mask,z:snow.reference,
                                    controls:snow.controls,pose:snow.status,stage:snow.phase.rawValue+1,
                                    hands:snow.count,masked:masked,snowPhase:snow.phase,
                                    spin:options.mode == .spin,spinSpeed:snow.spinSpeed,spinAngle:snow.spinAngle,
                                    snowTravel:snow.travel,snowGuide:snow.guide,snowProgress:snow.progress,snowTransition:snow.transitioning,captureTime:t,
                                    lost:snow.lost,measuredJoints:snow.measuredJoints,filtered:surface)
            }
            if options.mode == .crystal {
                let surface=stability.update(map,q[0]==255 ? nil:q,t)
                let scene=surface.z.withUnsafeBufferPointer { zs in
                    surface.q.withUnsafeBufferPointer { qs in
                        crystal.step(hands,t,video,zs.baseAddress!,k,qs.baseAddress,options)
                    }
                }
                let mask=stability.hand(crystal.covered ? crystal.shield.values:nil)
                let stage=crystal.gesture.stage
                let masked=options.occlude && crystal.reference>0 && !scene.facetDepth.isEmpty
                return SpatialFrame(scene:scene,packet:data,shield:mask,
                                    z:crystal.reference,controls:[],pose:"",stage:stage.rawValue+1,
                                    hands:crystal.handCount,masked:masked,crystalStage:stage,
                                    lost:crystal.gesture.lost,measuredJoints:crystal.measuredJoints,filtered:surface,
                                    foldProfile:scene.folding && crystal.covered ? crystal.shield.foldProfile:nil)
            }
            gesture.cards=options.mode == .cards
            gesture.tracker.rapid=options.rapid
            gesture.tracker.flakeScale=Float(options.size)*0.01
            let scene=gesture.step(hands,t,video,map,k,q[0]==255 ? nil:q,options.arc)
            let state=gesture.tracker
            let masked=options.occlude && state.zRef>0 && scene.ice.contains{$0.isPlate}
            let cover=masked && (state.coverL != nil || state.coverR != nil)
            if cover {
                shield.clear()
                if let (h,pose)=state.coverL {shield.add(h,pose,k,side:state.leftSide)}
                if let (h,pose)=state.coverR {shield.add(h,pose,k,side:state.rightSide)}
            }
            let stage=gesture.bursting ? 4:state.rendered ? 3:hands.count==2 ? 2:1
            let pose=state.predicted ? "Hold":state.gapCount==2 ? "Inward":state.reversed ? "Back":state.edge ? "Side":""
            return SpatialFrame(scene:scene,packet:data,shield:cover ? shield.values:nil,z:state.zRef,
                                controls:state.rendered ? state.path?.controls ?? []:[],pose:pose,
                                stage:stage,hands:hands.count,masked:masked,cards:gesture.cards,captureTime:t)
        }
        result.captureTime=t
        result.observations=hands
        result.shoulder=snow.sampledShoulder
        return result
    }
}

// A separate, bounded data path. Only pressing Start in a depth mode
// creates a USB receiver or a LiDAR renderer. Other modes keep Camera.
final class SpatialSession {
    private let link=SpatialUSB()
    // Only the main thread enters stop/connect, including cancellation
    // while a new model/pipeline is still being initialized.
    private var stopped=false
    private let work=DispatchQueue(label:"HardLight.Spatial.Tracker",qos:.userInteractive)
    private let slots=DispatchSemaphore(value:2)
    private var decoder:SpatialDecoder?
    let rates=LiveRates()
    func configure(_ options:SpatialOptions){work.async {self.decoder?.options=options}}
    func reset(){work.async {self.decoder?.reset()}}
    func stop(){stopped=true;link.stop()}
    deinit {link.stop()}

    func start(_ device:MTLDevice,_ resources:URL,_ options:SpatialOptions,
               deliver:@escaping (SpatialFrame,Renderer)->Void,ended:@escaping (String)->Void) {
        rates.configure(60)
        work.async { [weak self] in
            guard let self else{return}
            do {
                let renderer=try Renderer(device,resources.appendingPathComponent("Light.metal"),spatial:true)
                let decoder=try SpatialDecoder(device,resources)
                decoder.options=options;decoder.reset();self.decoder=decoder
                DispatchQueue.main.async { [weak self] in
                    self?.connect(renderer,deliver,ended)
                }
            } catch {DispatchQueue.main.async {ended(error.localizedDescription)}}
        }
    }
    // The owner drops this session on Stop. Never retain it from link callbacks.
    private func connect(_ renderer:Renderer,_ deliver:@escaping (SpatialFrame,Renderer)->Void,
                         _ ended:@escaping (String)->Void) {
        guard !stopped else{return}
        link.start(seconds:0,frame:{[weak self] data,t,stamp in
            guard let self else{return}
            if let sequence=stamp.sequence {self.rates.sequence(sequence)}
            self.rates.capture(SpatialDecoder.width,SpatialDecoder.height)
            guard self.slots.wait(timeout:.now()) == .success else{self.rates.busy();return}
            let gate=self.slots
            self.work.async { [weak self] in
                guard let self,let decoder=self.decoder else {gate.signal();return}
                autoreleasepool {
                    do {
                        let result=try decoder.decode(data,t,stamp)
                        if let trace=result.timing {self.rates.track(trace.tracked-trace.inference)}
                        DispatchQueue.main.async {
                            defer {gate.signal()}
                            deliver(result,renderer)
                        }
                    } catch {
                        gate.signal();self.link.stop()
                        DispatchQueue.main.async {ended(error.localizedDescription)}
                    }
                }
            }
        },ended:{ message in DispatchQueue.main.async {ended(message)} })
    }
}
