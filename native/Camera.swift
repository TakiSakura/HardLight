import AVFoundation
import Foundation
import Metal

struct Sample {
    let scene:Scene
    let stage:Stage
    let mode:Mode
    let phase:SnowPhase
    let lost:Bool
}
enum StartError: LocalizedError {
    case noDevice,permission,unsupported
    var errorDescription:String? {
        switch self {
        case .noDevice:return "No camera found. Connect a camera and try again."
        case .permission:return "Allow HardLight in System Settings → Privacy & Security → Camera."
        case .unsupported:return "This camera cannot supply frames. Try a different device."
        }
    }
}

final class Camera:NSObject,AVCaptureVideoDataOutputSampleBufferDelegate {
    private let queue=DispatchQueue(label:"HardLight.inference",qos:.userInteractive)
    private var session:AVCaptureSession?
    private var tracker:Tracker?
    private var gesture=Gesture()
    private let inputQueue=DispatchQueue(label:"HardLight.capture",qos:.userInteractive)
    // One in flight plus one waiting absorbs camera delivery jitter.
    private let available=DispatchSemaphore(value:2)
    private var rates=LiveRates()
    private var output:AVCaptureVideoDataOutput?
    private var send:((Result<Sample,Error>)->Void)?
    static func devices()->[AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera,.external,.continuityCamera],
                                          mediaType:.video,position:.unspecified).devices
    }
    func warm(_ device:MTLDevice,_ url:URL,completion:@escaping (Error?)->Void) {
        queue.async {
            do {
                let engine=try Tracker(device:device,url:url)
                let empty=buffer(224,224)
                CVPixelBufferLockBaseAddress(empty,[])
                memset(CVPixelBufferGetBaseAddress(empty),0,CVPixelBufferGetBytesPerRow(empty)*224)
                CVPixelBufferUnlockBaseAddress(empty,[])
                _=try engine.track(empty)
                self.tracker=engine
                completion(nil)
            } catch {completion(error)}
        }
    }
    func reset(_ swapped:Bool,_ mode:Mode) {
        guard !mode.usesLiDAR else {return}
        queue.async {self.gesture=Gesture(swap:swapped,mode:mode);self.tracker?.previous=[]}
    }
    func stop(){queue.async {self.shutdown()}}
    private func shutdown(){
        output?.setSampleBufferDelegate(nil,queue:nil)
        output=nil
        send=nil
        session?.stopRunning()
        session=nil
        tracker?.previous=[]
    }
    private func apply(_ device:AVCaptureDevice,_ session:AVCaptureSession,_ output:AVCaptureVideoDataOutput,
                       _ format:AVCaptureDevice.Format,_ mode:CaptureMode) throws {
        session.beginConfiguration()
        defer {session.commitConfiguration()}
        try device.lockForConfiguration()
        defer {device.unlockForConfiguration()}
        if device.activeFormat !== format {device.activeFormat=format}
        if #available(macOS 15.0,*),device.isAutoVideoFrameRateEnabled {device.isAutoVideoFrameRateEnabled=false}
        device.activeVideoMinFrameDuration=mode.duration
        device.activeVideoMaxFrameDuration=mode.duration
        if let connection=output.connection(with:.video) {
            if connection.isVideoMinFrameDurationSupported {connection.videoMinFrameDuration=mode.duration}
            if connection.isVideoMaxFrameDurationSupported {connection.videoMaxFrameDuration=mode.duration}
        }
    }
    func start(_ id:String,_ swapped:Bool,_ mode:Mode,_ rates:LiveRates,deliver:@escaping (Result<Sample,Error>)->Void) {
        guard !mode.usesLiDAR else {deliver(.failure(StartError.unsupported));return}
        queue.async {
            self.shutdown()
            do {
                guard let device=Self.devices().first(where:{$0.uniqueID==id}) ?? AVCaptureDevice.default(for:.video) else {throw StartError.noDevice}
                let capture=AVCaptureSession()
                let input=try AVCaptureDeviceInput(device:device)
                let output=AVCaptureVideoDataOutput()
                guard capture.canAddInput(input) else {throw StartError.unsupported}
                capture.addInput(input)
                guard capture.canAddOutput(output) else {throw StartError.unsupported}
                capture.addOutput(output)
                let preferred=CaptureMode.best(device)
                if let (_,mode)=preferred,mode.width==1920,mode.height==1080,
                   capture.canSetSessionPreset(.hd1920x1080) {
                    capture.sessionPreset = .hd1920x1080
                }
                // The input callback never waits for inference. Drop only at the bounded handoff.
                output.alwaysDiscardsLateVideoFrames=false
                var settings:[String:Any]=[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
                                      kCVPixelBufferMetalCompatibilityKey as String:true]
                if let (_,mode)=preferred {
                    settings[kCVPixelBufferWidthKey as String]=Int(mode.width)
                    settings[kCVPixelBufferHeightKey as String]=Int(mode.height)
                    settings[AVVideoScalingModeKey]=AVVideoScalingModeResizeAspectFill
                }
                output.videoSettings=settings
                self.output=output
                self.inputQueue.sync {self.rates=rates}
                if let c=output.connection(with:.video),c.isVideoMirroringSupported {
                    c.automaticallyAdjustsVideoMirroring=false;c.isVideoMirrored=false
                }
                if let (format,mode)=preferred {
                    try self.apply(device,capture,output,format,mode)
                    rates.configure(mode.fps)
                }
                self.gesture=Gesture(swap:swapped,mode:mode)
                self.session=capture;self.send=deliver
                output.setSampleBufferDelegate(self,queue:self.inputQueue)
                capture.startRunning()
                if !capture.isRunning {throw StartError.unsupported}
                if let (format,mode)=preferred {
                    try self.apply(device,capture,output,format,mode)
                    self.queue.asyncAfter(deadline:.now()+1) {
                        guard self.session === capture else {return}
                        if CommandLine.arguments.contains("--camera-test") {
                            print("Requested",mode.width,mode.height,"active",device.activeFormat.formatDescription.dimensions,device.activeVideoMinFrameDuration.seconds)
                        }
                        if device.activeFormat !== format || device.activeVideoMinFrameDuration != mode.duration ||
                            device.activeVideoMaxFrameDuration != mode.duration {
                            do { try self.apply(device,capture,output,format,mode) }
                            catch { self.shutdown();deliver(.failure(error)) }
                        }
                    }
                }
            } catch { self.shutdown();deliver(.failure(error)) }
        }
    }
    func captureOutput(_ output:AVCaptureOutput,didOutput sampleBuffer:CMSampleBuffer,from connection:AVCaptureConnection){
        guard let frame=CMSampleBufferGetImageBuffer(sampleBuffer) else {return}
        let t=CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let metrics=rates
        metrics.capture(CVPixelBufferGetWidth(frame),CVPixelBufferGetHeight(frame))
        guard available.wait(timeout:.now()) == .success else {return}
        queue.async {
            defer {self.available.signal()}
            guard self.output === output,let tracker=self.tracker else {return}
            do {
                let start=ProcessInfo.processInfo.systemUptime
                let phase=self.gesture.snow.phase
                let sweep=self.gesture.mode.isPairSnow && (phase == .sweep || phase == .chain)
                let hands=try tracker.track(frame,duoTime:sweep ? t:nil)
                self.gesture.update(hands,t,frame:frame)
                metrics.track(ProcessInfo.processInfo.systemUptime-start)
                let s=self.gesture
                let faces=s.mode.isSnow ? s.snow.art.thread:s.shapes
                let scene=Scene(video:frame,faces:faces,fingers:s.occluders,ice:s.snow.art.ice)
                self.send?(.success(Sample(scene:scene,stage:s.stage,mode:s.mode,phase:s.snow.phase,lost:s.lost)))
            } catch {self.send?(.failure(error));self.shutdown()}
        }
    }
}
