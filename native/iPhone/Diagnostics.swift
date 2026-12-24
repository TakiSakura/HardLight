import SwiftUI
import AVFoundation
import ARKit

struct Mode {
    let rgb, depth: AVCaptureDevice.Format
    let hz: Int
    var size: CMVideoDimensions {rgb.formatDescription.dimensions}
    var depthSize: CMVideoDimensions {depth.formatDescription.dimensions}
    var depthMax: Double {depth.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0}
    var label:String {"\(size.width)×\(size.height) · \(hz) fps"}
    var detail:String {"Depth \(depthSize.width)×\(depthSize.height)" + (depthMax > 0 ? String(format:" · up to %.1f fps",depthMax) : " · rate unknown")}
    var priority:Double {
        let nv12 = CMFormatDescriptionGetMediaSubType(rgb.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        return min(Double(hz),depthMax)*1e8 + Double(depthSize.width*depthSize.height)*10 + (nv12 ? 1:0)
    }
}
func modesFor(_ device: AVCaptureDevice?) -> [Mode] {
    var best=[String:Mode]()
    for video in device?.formats ?? [] {
        for depth in video.supportedDepthDataFormats {
            for range in video.videoSupportedFrameRateRanges {
                let rates:Set<Int> = [30,60,120,Int(floor(range.maxFrameRate+0.00001))]
                for hz in rates where hz>0 && Double(hz)>=range.minFrameRate-0.00001 && Double(hz)<=range.maxFrameRate+0.00001 {
                    let m=Mode(rgb:video,depth:depth,hz:hz)
                    if m.priority > (best[m.label]?.priority ?? -1) { best[m.label]=m }
                }
            }
        }
    }
    return best.values.sorted {
        let a=$0.size,b=$1.size
        let fullA=a.width==1920 && a.height==1080,fullB=b.width==1920 && b.height==1080
        if fullA != fullB {return fullA}
        if $0.hz != $1.hz {return $0.hz > $1.hz}
        return $0.label < $1.label
    }
}

struct Meter {
    var first:Double?,last:Double?,count=0
    mutating func add(_ t:Double) {
        guard t.isFinite, t > (last ?? -.infinity) else {return}
        if first == nil { first=t }
        count+=1;last=t
    }
    var rate:String {
        guard let a=first,let b=last,b-a>=1 else {return "Not enough samples"}
        return String(format:"%.2f",Double(count-1)/(b-a))
    }
}
final class TestRun:NSObject, AVCaptureDataOutputSynchronizerDelegate {
    private let q=DispatchQueue(label:"HL.measure")
    private var session:AVCaptureSession?
    private var sync:AVCaptureDataOutputSynchronizer?
    private let v=AVCaptureVideoDataOutput(),d=AVCaptureDepthDataOutput()
    private var video=Meter(),depth=Meter(),paired=Meter()
    private var start=0.0
    private var completion:((String)->Void)?
    func run(_ device:AVCaptureDevice,_ m:Mode,_ done:@escaping(String)->Void) {
        q.async {
            self.completion=done
            let s=AVCaptureSession()
            self.session=s
            do {
                let input=try AVCaptureDeviceInput(device:device)
                guard s.canAddInput(input) else {self.finish("Could not add the camera input.");return}
                s.addInput(input)
                s.sessionPreset = .inputPriority
                try device.lockForConfiguration()
                device.activeFormat=m.rgb
                device.activeDepthDataFormat=m.depth
                let step=CMTime(value:1,timescale:Int32(m.hz))
                device.activeVideoMinFrameDuration=step
                device.activeVideoMaxFrameDuration=step
                device.unlockForConfiguration()
                self.v.alwaysDiscardsLateVideoFrames=true
                self.d.alwaysDiscardsLateDepthData=true
                self.d.isFilteringEnabled=false
                guard s.canAddOutput(self.v) else {self.finish("Could not configure video output.");return}
                s.addOutput(self.v)
                guard s.canAddOutput(self.d) else {self.finish("Could not configure depth output.");return}
                s.addOutput(self.d)
                let sync=AVCaptureDataOutputSynchronizer(dataOutputs:[self.v,self.d])
                self.sync=sync;sync.setDelegate(self,queue:self.q)
                s.startRunning()
                guard s.isRunning else {self.finish("The camera did not start.");return}
                self.start=ProcessInfo.processInfo.systemUptime+2
                self.q.asyncAfter(deadline:.now()+12) {
                    let size=device.activeFormat.formatDescription.dimensions
                    self.finish("RGB \(self.video.rate) · Depth \(self.depth.rate) fps\nMatched RGB and depth: \(self.paired.rate) fps (\(self.paired.count) pairs)\nVideo resolution: \(size.width)×\(size.height)")
                }
            } catch {self.finish(error.localizedDescription)}
        }
    }
    func cancel(){q.async{self.finish("Stopped")}}
    private func finish(_ message:String) {
        guard let done=completion else {return}
        completion=nil;sync?.setDelegate(nil,queue:nil);sync=nil
        session?.stopRunning();session=nil
        DispatchQueue.main.async {done(message)}
    }
    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer, didOutput data: AVCaptureSynchronizedDataCollection) {
        guard completion != nil, ProcessInfo.processInfo.systemUptime >= start else {return}
        var vt:Double?
        if let rgb=data.synchronizedData(for:v) as? AVCaptureSynchronizedSampleBufferData,!rgb.sampleBufferWasDropped {
            vt=rgb.timestamp.seconds;video.add(rgb.timestamp.seconds)
        }
        if let z=data.synchronizedData(for:d) as? AVCaptureSynchronizedDepthData,!z.depthDataWasDropped {
            let count=depth.count
            depth.add(z.timestamp.seconds)
            if let vt, depth.count>count {paired.add(vt)}
        }
    }
}

struct Home:View {
    @StateObject private var lab=Lab()
    @Environment(\.scenePhase) var phase
    @State private var modes=[Mode]()
    @State private var results=[String:String]()
    @State private var running:String?
    @State private var test:TestRun?
    @State private var device:AVCaptureDevice?
    @State private var note="Checking camera capabilities…"
    @State private var loaded=false
    func measure(_ m:Mode) {
        guard let device, running==nil else {return}
        running=m.label
        Task { @MainActor in
            let ok=await AVCaptureDevice.requestAccess(for:.video)
            guard ok,phase != .background else {results[m.label]="Allow camera access in Settings and keep this app open.";running=nil;return}
            let r=TestRun()
            test=r
            r.run(device,m){value in results[m.label]=value;saveNumbers();running=nil;test=nil}
        }
    }
    func saveNumbers() {
        let summary = ([note] + modes.map {m in m.label + " | " + m.detail + " | " + (results[m.label] ?? "Not tested")}).joined(separator:"\n")
        try? summary.write(to:URL.documentsDirectory.appendingPathComponent("rates.txt"),atomically:true,encoding:.utf8)
    }
    var body:some View {
        NavigationStack {
            List {
                LabPanel(lab:lab).disabled(running != nil)
                Section {
                    Text(note).font(.headline)
                    Text("ARKit scene depth · " + (ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) ? "Supported" : "Unavailable"))
                    if !modes.isEmpty {
                        Text("Only rear camera formats with LiDAR depth are shown. Each mode favors a higher depth frame rate.").font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text("HardLight  /  RGB + LiDAR") }
                if !modes.isEmpty {
                    Section {
                        ForEach(modes,id:\.label) { m in
                            VStack(alignment:.leading,spacing:7) {
                                Text(m.label).font(.headline.monospacedDigit())
                                Text(m.detail).font(.subheadline).foregroundStyle(.secondary)
                                if let result=results[m.label] { Text(result).font(.callout.monospacedDigit()).foregroundStyle(.mint) }
                                if running==m.label {
                                    HStack {ProgressView();Text("2 s warm-up · 10 s test").font(.caption);Spacer();Button("Stop"){test?.cancel()}.buttonStyle(.borderless)}
                                } else {
                                    Button("Run Test"){measure(m)}.buttonStyle(.bordered).disabled(running != nil || !lab.stage.isEmpty)
                                }
                            }.padding(.vertical,5)
                        }
                    } header:{Text("AVFoundation  /  Available Modes")} footer:{Text("Tap Run Test to start the camera and keep the app open. This test measures frame timing without saving or sending images. Depth fps counts the depth maps delivered per second.")}
                }
                let all=results.merging(lab.reports){_,b in b}
                if !all.isEmpty {
                    ShareLink(item:all.keys.sorted().map { $0+"\n"+(all[$0] ?? "") }.joined(separator:"\n\n")) {Label("Share Test Results",systemImage:"square.and.arrow.up")}
                }
            }
            .navigationTitle("Camera Diagnostics").tint(.mint).preferredColorScheme(.dark)
            .onAppear {
                guard !loaded else {return};loaded=true
                let args=ProcessInfo.processInfo.arguments
                if let mode=ProcessInfo.processInfo.environment["HL_AGE"] {lab.runAge(mode)}
                if let token=ProcessInfo.processInfo.environment["HL_LIVE"] {lab.runLive(token)}
                if args.contains("--benchUSB"){lab.runUSB()}
                if args.contains("--benchAR"){lab.runAR()}
                if args.contains("--bench4K"){lab.runAR(true)}
                device=AVCaptureDevice.default(.builtInLiDARDepthCamera,for:.video,position:.back)
                defer { saveNumbers() }
                modes=modesFor(device)
                if device==nil {note="No rear LiDAR camera found.";return}
                let full=modes.filter{$0.size.width==1920 && $0.size.height==1080}
                if let top=full.first {note="Max 1080p video rate with depth · \(top.hz) fps"}
                else {note="No 1080p formats with depth available."}
            }
            .onChange(of:phase){_,new in if new == .background {test?.cancel();lab.stop()}}
        }
    }
}
@main struct DiagnosticsApp:App {
    var body:some Scene { WindowGroup {Home()} }
}

import Darwin
private func rateText(_ x: Double) -> String { String(format:"%.2f",x) }
private func nowHL() -> Double { ProcessInfo.processInfo.systemUptime }

final class ARProbe:NSObject, ARSessionDelegate {
    let session=ARSession()
    private var video=Meter(),depth=Meter(), changed=Meter()
    private var lastMap=Data()
    private var rgbSize="",depthSize="",same=0,limited=0
    private var start=0.0,active=false
    private var completion:((String)->Void)?
    private var lastTime=0.0,gaps=[Double]()
    private var mode=""
    func begin(_ format:ARConfiguration.VideoFormat, done:@escaping(String)->Void) {
        let config=ARWorldTrackingConfiguration()
        config.videoFormat=format
        config.frameSemantics = .sceneDepth
        config.planeDetection=[]
        config.environmentTexturing = .none
        mode="Target \(Int(format.imageResolution.width))×\(Int(format.imageResolution.height)) at \(format.framesPerSecond) fps"
        completion=done
        session.delegateQueue = .main
        session.delegate=self
        active=true
        start=nowHL()+3
        session.run(config,options:[.resetTracking,.removeExistingAnchors])
        DispatchQueue.main.asyncAfter(deadline:.now()+18){[weak self=self] in self?.end()}
    }
    func session(_ session:ARSession,didUpdate frame:ARFrame) {
        guard active,nowHL()>=start,frame.timestamp>lastTime else{return}
        let t=frame.timestamp
        if lastTime>0 {gaps.append(1000*(t-lastTime))}
        lastTime=t
        video.add(t)
        if case .normal = frame.camera.trackingState {} else {limited+=1}
        let color=frame.capturedImage
        rgbSize="\(CVPixelBufferGetWidth(color))×\(CVPixelBufferGetHeight(color))"
        guard let z=frame.sceneDepth?.depthMap else{return}
        depth.add(t)
        let w=CVPixelBufferGetWidth(z),h=CVPixelBufferGetHeight(z),stride=CVPixelBufferGetBytesPerRow(z)
        depthSize="\(w)×\(h)"
        guard CVPixelBufferGetPixelFormatType(z)==kCVPixelFormatType_DepthFloat32,
              CVPixelBufferLockBaseAddress(z,.readOnly)==kCVReturnSuccess else {return}
        defer {CVPixelBufferUnlockBaseAddress(z,.readOnly)}
        guard let p=CVPixelBufferGetBaseAddress(z) else{return}
        var map=Data(capacity:w*h*4)
        if stride==w*4 {map.append(p.assumingMemoryBound(to:UInt8.self),count:w*h*4)}
        else {for i in 0..<h {map.append(p.advanced(by:i*stride).assumingMemoryBound(to:UInt8.self),count:w*4)}}
        if lastMap==map {same+=1} else {changed.add(t)}
        lastMap=map
    }
    func session(_ session:ARSession,didFailWithError error:Error){end(error.localizedDescription)}
    func sessionWasInterrupted(_ session:ARSession){end("The system interrupted the test.")}
    func end(_ message:String?=nil){
        guard active else{return}
        active=false;session.pause();session.delegate=nil;lastMap=Data()
        gaps.sort()
        let p95=gaps.isEmpty ? 0:gaps[Int(Double(gaps.count-1)*0.95)]
        let report=[
            mode,
            "RGB \(rgbSize) · \(video.rate) fps (\(video.count))",
            "Depth \(depthSize) · \(depth.rate) fps (\(depth.count))",
            "Identical consecutive depth maps: \(same) of \(max(0,changed.count+same-1)) pairs",
            "P95 frame interval: \(rateText(p95)) ms · Limited tracking: \(limited) frames",
            "Duration: \(rateText((video.last ?? 0)-(video.first ?? 0))) s"
        ].joined(separator:"\n")
        completion?(message ?? report); completion=nil
    }
}

enum BenchError:Error { case io,timeout,invalid }
final class WireProbe {
    private let queue=DispatchQueue(label:"HL.usb",qos:.userInitiated)
    private let gate=NSLock()
    private var cancelled=false
    private var stopped:Bool {gate.lock();defer{gate.unlock()};return cancelled}
    func cancel(){gate.lock();cancelled=true;gate.unlock()}
    func run(progress:@escaping(String)->Void,done:@escaping(String)->Void){
        queue.async {
            let result:String
            do {result=try self.serve(progress)} catch {
                result=self.stopped ? "Stopped" : "Connection failed · \(error)\nCheck the USB data cable and the test program on your Mac."
            }
            DispatchQueue.main.async{done(result)}
        }
    }
    private func serve(_ status:@escaping(String)->Void)throws->String{
        let server=socket(AF_INET,SOCK_STREAM,0)
        guard server>=0 else{throw BenchError.io}
        defer{close(server)}
        var yes:Int32=1
        setsockopt(server,SOL_SOCKET,SO_REUSEADDR,&yes,4)
        var addr=sockaddr_in()
        addr.sin_len=UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family=sa_family_t(AF_INET)
        addr.sin_addr.s_addr=inet_addr("127.0.0.1")
        addr.sin_port=UInt16(49236).bigEndian
        let bound=withUnsafePointer(to:&addr){ ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1){ Darwin.bind(server,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound==0,listen(server,1)==0 else{throw BenchError.io}
        DispatchQueue.main.async{status("Waiting for Mac · Connect within 60 s")}
        var f=pollfd(fd:server,events:Int16(POLLIN),revents:0)
        let deadline=nowHL()+60
        while !stopped && nowHL()<deadline && poll(&f,1,200)<=0 {}
        guard !stopped,nowHL()<deadline else{throw BenchError.timeout}
        let fd=accept(server,nil,nil)
        guard fd>=0 else{throw BenchError.io}
        defer{close(fd)}
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,4)
        setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&yes,4)
        var timeout=timeval(tv_sec:6,tv_usec:0)
        for opt in [SO_RCVTIMEO,SO_SNDTIMEO] {setsockopt(fd,SOL_SOCKET,opt,&timeout,socklen_t(MemoryLayout<timeval>.size))}
        let cap=512*1024
        let buf=UnsafeMutableRawPointer.allocate(byteCount:cap,alignment:64)
        defer{buf.deallocate()}
        arc4random_buf(buf,cap)
        func transfer(_ sending:Bool,_ count:Int)throws{
            var remaining=count
            while remaining>0 {
                if stopped {throw BenchError.io}
                let size=min(remaining,cap)
                let n=sending ? send(fd,buf,size,0):recv(fd,buf,size,0)
                guard n>0 else{throw BenchError.io}
                remaining-=n
            }
        }
        func byte()throws->UInt8{try transfer(false,1);return buf.load(as:UInt8.self)}
        guard try byte()==0x48,try byte()==0x4C,try byte()==2 else{throw BenchError.invalid}
        try transfer(true,1)
        let end=nowHL()+100
        var previous:UInt8=255
        while !stopped,nowHL()<end {
            let op=try byte()
            if op != previous {
                previous=op
                let titles=["Small packet round trip","iPhone → Mac","Mac → iPhone","Single 1080p frame","Single 4K frame","Single depth map","Compressed frame sample","Saving results"]
                if op<8 {let label=titles[Int(op)];DispatchQueue.main.async{status(label)}}
            }
            switch op {
            case 0:try transfer(true,1)
            case 1:try transfer(true,128*1024*1024)
            case 2:try transfer(false,128*1024*1024);try transfer(true,1)
            case 3:try transfer(true,1920*1080*3/2)
            case 4:try transfer(true,3840*2160*3/2)
            case 5:try transfer(true,256*192*4)
            case 6:try transfer(true,65536)
            case 7:
                var bytes=[UInt8]()
                while bytes.count<3000 {
                    let c=try byte()
                    if c==0 {try transfer(true,1);return String(decoding:bytes,as:UTF8.self)}
                    bytes.append(c)
                }
                throw BenchError.invalid
            default:throw BenchError.invalid
            }
        }
        throw BenchError.timeout
    }
}

@MainActor final class Lab:ObservableObject {
    @Published var reports=[String:String]()
    @Published var stage=""
    var ar:ARProbe?
    var wire:WireProbe?
    var age:CaptureAge?
    var live:LiveStream?
    var formats:[ARConfiguration.VideoFormat] {
        guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else{return []}
        return ARWorldTrackingConfiguration.supportedVideoFormats.filter{$0.captureDevicePosition == .back}.sorted{
            if $0.framesPerSecond != $1.framesPerSecond{return $0.framesPerSecond>$1.framesPerSecond}
            return $0.imageResolution.width>$1.imageResolution.width
        }
    }
    var best:ARConfiguration.VideoFormat? {formats.first(where:{$0.framesPerSecond==60 && $0.imageResolution.width==1920}) ?? formats.first}
    var alternate:ARConfiguration.VideoFormat? {formats.first(where:{$0.imageResolution.width==3840})}
    // Saved reports contain formatted text. Keep older reports in their original language.
    private func reportKey(_ name:String)->String {"report.en." + name}
    init(){
        for key in ["ARKit","ARKit 4K","USB","ARKit + USB"] {reports[key]=UserDefaults.standard.string(forKey:reportKey(key))}
    }
    func finish(_ name:String,_ text:String){
        UIApplication.shared.isIdleTimerDisabled=false
        stage="";ar=nil;wire=nil;live=nil;age=nil
        reports[name]=text
        UserDefaults.standard.set(text,forKey:reportKey(name))
        let info=reports.keys.sorted().map{ $0+"\n"+(reports[$0] ?? "") }.joined(separator:"\n\n")
        try? info.write(to:URL.documentsDirectory.appendingPathComponent("bench.txt"),atomically:true,encoding:.utf8)
    }
    func runAR(_ four:Bool=false){
        let name=four ? "ARKit 4K":"ARKit"
        guard stage.isEmpty else{return}
        guard let format=four ? alternate:best else{finish(name,"No matching ARKit format found.");return}
        stage="Checking camera access…"
        Task { @MainActor in
            guard await AVCaptureDevice.requestAccess(for:.video),UIApplication.shared.applicationState != .background else{finish(name,"Allow camera access and keep this app open.");return}
            guard !stage.isEmpty else{return}
            UIApplication.shared.isIdleTimerDisabled=true
            stage="ARKit · 3 s warm-up · 15 s test"
            let probe=ARProbe();ar=probe
            probe.begin(format){[weak self=self] text in self?.finish(name,text)}
        }
    }
    func runAge(_ mode:String){
        guard stage.isEmpty,["arDepth","arLean","arRGB","avDepth","avRGB"].contains(mode) else{return}
        stage="Timing camera delivery · "+mode+" · 18 s"
        Task { @MainActor in
            guard await AVCaptureDevice.requestAccess(for:.video),UIApplication.shared.applicationState != .background else{finish("Camera delivery latency","Allow camera access first.");return}
            guard !stage.isEmpty else{return}
            UIApplication.shared.isIdleTimerDisabled=true
            let a=CaptureAge();age=a
            a.begin(mode) { [weak self=self] result in self?.finish("Camera delivery latency",result) }
        }
    }
    func runLive(_ token:String){
        let name="ARKit + USB"
        guard stage.isEmpty else{return}
        guard let f=formats.first(where:{$0.framesPerSecond==60 && $0.imageResolution==CGSize(width:1920,height:1440)}) else{finish(name,"ARKit does not support 1920×1440 at 60 fps on this device.");return}
        stage="Preparing the 1920×1440 camera stream…"
        Task { @MainActor in
            guard await AVCaptureDevice.requestAccess(for:.video),UIApplication.shared.applicationState != .background else{finish(name,"Allow camera access and keep this app open.");return}
            guard !stage.isEmpty else{return}
            UIApplication.shared.isIdleTimerDisabled=true
            let l=LiveStream();live=l
            let secs=Int(ProcessInfo.processInfo.environment["HL_SECONDS"] ?? "60") ?? 60
            l.begin(f,token,secs,status:{ [weak self=self] s in self?.stage=s },completion:{[weak self=self] text in self?.finish(name,text)})
            if l.continuous {stage="Connecting to Mac · Verifying USB…"}
        }
    }
    func runUSB(){
        guard stage.isEmpty else{return}
        UIApplication.shared.isIdleTimerDisabled=true
        stage="Preparing USB test…"
        let w=WireProbe();wire=w
        w.run(progress:{ [weak self=self] s in self?.stage=s },done:{[weak self=self] text in self?.finish("USB",text)})
    }
    func stop(){
        ar?.end("Stopped");wire?.cancel();live?.cancel();age?.cancel()
        if wire==nil && live==nil {stage=""}
    }
}

struct LabPanel:View {
    @ObservedObject var lab:Lab
    var body:some View {
        Section {
            if !lab.stage.isEmpty {
                if lab.live?.continuous == true {
                    VStack(alignment:.leading,spacing:10) {
                        Label(lab.stage,systemImage:"video.fill").font(.headline).foregroundStyle(.mint)
                        Text("The rear camera and LiDAR stream only to your paired Mac. Leave this app or disconnect USB to stop.").font(.subheadline)
                        Button("Stop Streaming",role:.destructive){lab.stop()}.buttonStyle(.borderedProminent)
                    }.padding(.vertical,6)
                } else {
                    HStack {ProgressView();Text(lab.stage).font(.subheadline);Spacer();Button("Stop"){lab.stop()}.buttonStyle(.borderless)}
                }
            } else {
                Button("Test ARKit · High Frame Rate"){lab.runAR()}.buttonStyle(.borderedProminent)
                if lab.alternate != nil {Button("Test ARKit · 4K"){lab.runAR(true)}.buttonStyle(.bordered)}
                Button("Test USB · Connect to Mac"){lab.runUSB()}.buttonStyle(.bordered)
            }
            ForEach(lab.reports.keys.sorted(),id:\.self) { k in
                VStack(alignment:.leading,spacing:6){
                    Text(k).font(.headline).foregroundStyle(.mint)
                    Text(lab.reports[k] ?? "").font(.footnote.monospacedDigit()).textSelection(.enabled)
                }
            }
        } header:{Text("HardLight 1.6  /  Device Tests")} footer:{Text("On your paired Mac, choose a LiDAR mode and click Start USB. Camera images, depth maps and orientation data travel over USB. This app does not save camera frames. The USB test uses synthetic data.")}
    }
}

// USB-only in practice via paired Mac usbmuxd, phone listener restricted to loopback.
// The short-lived per-launch challenge is supplied by the local receiver.
final class LiveStream:NSObject, ARSessionDelegate {
    // Opt-in trailer, leaving the original benchmarks wire-compatible.
    private let metric=ProcessInfo.processInfo.environment["HL_METRIC"]=="1"
    private let sendUp=ProcessInfo.processInfo.environment["HL_UP"]=="1"
    private(set) var continuous=false
    private let noConfidence=[UInt8](repeating:255,count:256*192)
    private let io=DispatchQueue(label:"HL.live.io",qos:.userInitiated)
    private let capture=DispatchQueue(label:"HL.live.ar",qos:.userInitiated)
    private let slots=DispatchSemaphore(value:2)
    private let ar=ARSession()
    private var fd:Int32 = -1
    private var running=false
    private var start=0.0, duration=0.0
    private var frames=0,missing=0,busy=0,sent=0
    private var previousAck=0.0
    private var done:((String)->Void)?
    private let gate=NSLock()
    private var cancelled=false
    private var stopped:Bool{gate.lock();defer{gate.unlock()};return cancelled}
    // Only io closes the socket. Interrupt an in-flight send or ACK on
    // cancellation, serializing shutdown with accept/close to prevent fd reuse.
    private func interrupt(){
        gate.lock();defer{gate.unlock()}
        cancelled=true
        if fd>=0 {_ = shutdown(fd,SHUT_RDWR)}
    }
    func cancel(){
        interrupt()
        capture.async{self.finish("Stopped")}
    }
    // Runs between complete packet/ACK exchanges, even if ARKit stops
    // producing depth maps. Peeking never consumes bytes on the wire.
    private func watchPeer(){
        io.asyncAfter(deadline:.now()+0.30){[weak self=self] in
            guard let self,!self.stopped,self.fd>=0 else{return}
            var peer=pollfd(fd:self.fd,events:Int16(POLLIN),revents:0)
            let n=poll(&peer,1,0)
            var disconnected=n<0 && errno != EINTR
            if n>0 {
                disconnected = peer.revents & Int16(POLLERR|POLLHUP|POLLNVAL) != 0
                if !disconnected && peer.revents & Int16(POLLIN) != 0 {
                    var byte:UInt8=0
                    let r=recv(self.fd,&byte,1,MSG_PEEK|MSG_DONTWAIT)
                    disconnected = r==0 || (r<0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)
                }
            }
            if disconnected {
                self.interrupt()
                self.capture.async{self.finish("Mac disconnected. Camera stopped.")}
            } else {self.watchPeer()}
        }
    }
    private func writeAll(_ data:UnsafeRawPointer,_ bytes:Int)throws {
        var pos=0
        while pos<bytes {
            let n=send(fd,data.advanced(by:pos),bytes-pos,0)
            guard n>0 else {throw BenchError.io}
            pos+=n
        }
    }
    private func header(_ numbers:[Double])throws {
        try numbers.withUnsafeBytes{try writeAll($0.baseAddress!,$0.count)}
    }
    private func readByte()throws->UInt8 {
        var b:UInt8=0
        guard recv(fd,&b,1,0)==1 else {throw BenchError.io}
        return b
    }
    private func syncClock()throws {
        for _ in 0..<100 {
            guard try readByte()==83 else{throw BenchError.invalid}
            try header([nowHL()])
        }
    }
    private func openLink(_ token:String)throws {
        let server=socket(AF_INET,SOCK_STREAM,0)
        guard server>=0 else{throw BenchError.io}
        defer{close(server)}
        var yes:Int32=1
        setsockopt(server,SOL_SOCKET,SO_REUSEADDR,&yes,4)
        var addr=sockaddr_in()
        addr.sin_len=UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family=sa_family_t(AF_INET)
        addr.sin_addr.s_addr=inet_addr("127.0.0.1")
        addr.sin_port=UInt16(49236).bigEndian
        let bound=withUnsafePointer(to:&addr){ ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1){ Darwin.bind(server,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound==0,listen(server,1)==0 else{throw BenchError.io}
        var f=pollfd(fd:server,events:Int16(POLLIN),revents:0)
        let deadline=nowHL()+25
        while !stopped && nowHL()<deadline && poll(&f,1,200)<=0 {}
        guard !stopped,nowHL()<deadline else{throw BenchError.timeout}
        guard fcntl(server,F_SETFL,O_NONBLOCK)>=0 else{throw BenchError.io}
        let client=accept(server,nil,nil)
        guard client>=0 else{throw BenchError.io}
        gate.lock();fd=client;let aborted=cancelled;gate.unlock()
        guard !aborted,fcntl(client,F_SETFL,0)>=0 else{throw BenchError.io}
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,4)
        setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&yes,4)
        var timeout=timeval(tv_sec:6,tv_usec:0)
        for opt in [SO_RCVTIMEO,SO_SNDTIMEO] {
            guard setsockopt(fd,SOL_SOCKET,opt,&timeout,socklen_t(MemoryLayout<timeval>.size))==0 else{throw BenchError.io}
        }
        guard token.utf8.count==32 else{throw BenchError.invalid}
        var key=[UInt8](repeating:0,count:32)
        let got=key.withUnsafeMutableBytes{recv(fd,$0.baseAddress!,32,MSG_WAITALL)}
        guard got==32,key==Array(token.utf8) else{throw BenchError.invalid}
        if metric {try Array((sendUp ? "KCF2":"KCF1").utf8).withUnsafeBytes{try writeAll($0.baseAddress!,4)}}
        if ProcessInfo.processInfo.environment["HL_PRIME"]=="1" {
            let dummy=Data(repeating:0,count:4343808)
            for _ in 0..<3 {
                try dummy.withUnsafeBytes{try writeAll($0.baseAddress!,dummy.count)}
                guard try readByte()==65 else{throw BenchError.invalid}
            }
        }
        try syncClock()
    }
    func begin(_ format:ARConfiguration.VideoFormat,_ token:String,_ seconds:Int, status:@escaping(String)->Void, completion:@escaping(String)->Void){
        done=completion
        continuous=metric && seconds==0
        duration=Double(max(10,min(120,seconds)))
        io.async {
            do {try self.openLink(token)} catch {
                self.closeLink(self.stopped ? "Stopped":"USB connection failed · \(error)")
                return
            }
            if self.continuous {self.watchPeer()}
            self.capture.async {
                guard !self.stopped else{self.io.async{self.closeLink("Stopped")};return}
                let c=ARWorldTrackingConfiguration()
                c.videoFormat=format;c.frameSemantics = .sceneDepth
                c.worldAlignment = .gravity
                c.environmentTexturing = .none
                if ProcessInfo.processInfo.environment["HL_LEAN"]=="1" {c.isLightEstimationEnabled=false}
                self.ar.delegateQueue=self.capture;self.ar.delegate=self
                self.running=true
                self.start=nowHL()+3
                self.ar.run(c,options:[.resetTracking,.removeExistingAnchors])
                if self.continuous {
                    DispatchQueue.main.async{status("Streaming to Mac over USB")}
                } else {
                    DispatchQueue.main.async{status("Live stream · 3 s warm-up · \(Int(self.duration)) s test")}
                    self.capture.asyncAfter(deadline:.now()+self.duration+3){[weak self=self] in self?.finish(nil)}
                }
            }
        }
    }
    private func closeLink(_ text:String){
        gate.lock()
        if fd>=0 {close(fd);fd = -1}
        gate.unlock()
        let callback=done;done=nil
        DispatchQueue.main.async{callback?(text)}
    }
    private func finish(_ msg:String?){
        guard running else{return}
        running=false;ar.pause();ar.delegate=nil
        if msg != nil {interrupt()}
        io.async{
            if let msg {self.closeLink(msg);return}
            do {
                try self.header([-1,Double(self.frames),Double(self.missing),Double(self.busy),self.previousAck,Double(self.sent),self.duration,0,0,0])
                try self.syncClock()
                var bytes=[UInt8]()
                while bytes.count<1500 {
                    let c=try self.readByte()
                    if c==0 {break}
                    bytes.append(c)
                }
                self.closeLink(String(decoding:bytes,as:UTF8.self))
            } catch {self.closeLink("Test complete. No report received from the Mac.")}
        }
    }
    private func plane(_ base:UnsafeMutableRawPointer?,_ stride:Int,_ row:Int,_ height:Int)throws{
        guard let base, stride>=row else{throw BenchError.invalid}
        if stride==row {try writeAll(base,row*height)}
        else {
            var packed=Data(capacity:row*height)
            for y in 0..<height {packed.append(base.advanced(by:y*stride).assumingMemoryBound(to:UInt8.self),count:row)}
            try packed.withUnsafeBytes{try writeAll($0.baseAddress!,row*height)}
        }
    }
    private func transmit(_ v:CVPixelBuffer,_ z:CVPixelBuffer,_ seq:Int,_ stamp:Double,_ callback:Double,_ limited:Double,_ heat:Int,_ k:SIMD4<Float>,_ quality:CVPixelBuffer?,_ up:SIMD3<Float>)throws {
        let fmt=CVPixelBufferGetPixelFormatType(v)
        guard CVPixelBufferGetWidth(v)==1920,CVPixelBufferGetHeight(v)==1440,
              fmt==kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt==kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(v)==2,CVPixelBufferGetWidth(z)==256,CVPixelBufferGetHeight(z)==192,
              CVPixelBufferGetPixelFormatType(z)==kCVPixelFormatType_DepthFloat32 else{throw BenchError.invalid}
        let sendTime=nowHL()
        guard CVPixelBufferLockBaseAddress(v,.readOnly)==kCVReturnSuccess else{throw BenchError.io}
        defer {CVPixelBufferUnlockBaseAddress(v,.readOnly)}
        guard CVPixelBufferLockBaseAddress(z,.readOnly)==kCVReturnSuccess else{throw BenchError.io}
        defer {CVPixelBufferUnlockBaseAddress(z,.readOnly)}
        try header([Double(seq),stamp,callback,sendTime,previousAck,limited,Double(heat),Double(fmt),256,192])
        for i in 0..<2 {
            try plane(CVPixelBufferGetBaseAddressOfPlane(v,i),CVPixelBufferGetBytesPerRowOfPlane(v,i),1920,1440>>i)
        }
        try plane(CVPixelBufferGetBaseAddress(z),CVPixelBufferGetBytesPerRow(z),1024,192)
        if metric {
            try withUnsafeBytes(of:k){try writeAll($0.baseAddress!,16)}
            if let q=quality, CVPixelBufferGetWidth(q)==256, CVPixelBufferGetHeight(q)==192,
               CVPixelBufferGetPixelFormatType(q)==kCVPixelFormatType_OneComponent8,
               CVPixelBufferLockBaseAddress(q,.readOnly)==kCVReturnSuccess {
                defer{CVPixelBufferUnlockBaseAddress(q,.readOnly)}
                try plane(CVPixelBufferGetBaseAddress(q),CVPixelBufferGetBytesPerRow(q),256,192)
            } else {
                try noConfidence.withUnsafeBytes{try writeAll($0.baseAddress!,$0.count)}
            }
            if sendUp {try withUnsafeBytes(of:up){try writeAll($0.baseAddress!,12)}}
        }
        guard try readByte()==65 else{throw BenchError.invalid}
        previousAck=nowHL();sent+=1
    }
    func session(_ session:ARSession,didUpdate frame:ARFrame){
        let callback=nowHL()
        guard running,callback>=start,(continuous || callback<start+duration) else{return}
        frames+=1
        guard let z=frame.sceneDepth?.depthMap else{missing+=1;return}
        guard slots.wait(timeout:.now()) == .success else{busy+=1;return}
        let m=frame.camera.intrinsics
        let k=SIMD4<Float>(m.columns.0.x,m.columns.1.y,m.columns.2.x,m.columns.2.y)
        // R^T * worldUp from this exact RGB-D exposure. Camera right, up,
        // back become mirrored image X, down Y and forward optical Z.
        let r=frame.camera.transform
        let up = -SIMD3<Float>(r.columns.0.y,r.columns.1.y,r.columns.2.y)
        let quality=metric ? frame.sceneDepth?.confidenceMap:nil
        let seq=frames,stamp=frame.timestamp,v=frame.capturedImage,heat=ProcessInfo.processInfo.thermalState.rawValue
        let limited:Double
        if case .normal=frame.camera.trackingState {limited=0}else{limited=1}
        io.async {
            defer{self.slots.signal()}
            guard !self.stopped else{return}
            do {try self.transmit(v,z,seq,stamp,callback,limited,heat,k,quality,up)}
            catch {
                let reason=self.stopped ? "Stopped":self.continuous ? "USB disconnected. Camera stopped.":"Stream interrupted · \(error)"
                self.interrupt()
                self.capture.async{self.finish(reason)}
            }
        }
    }
    func session(_ session:ARSession,didFailWithError error:Error){finish(error.localizedDescription)}
    func sessionWasInterrupted(_ session:ARSession){finish("ARKit session interrupted.")}
}

// Compare the phone-side delivery times without USB or image recording.
final class CaptureAge:NSObject,AVCaptureVideoDataOutputSampleBufferDelegate,AVCaptureDepthDataOutputDelegate,ARSessionDelegate {
    private let q=DispatchQueue(label:"HL.age",qos:.userInitiated)
    private let s=AVCaptureSession(),v=AVCaptureVideoDataOutput(),z=AVCaptureDepthDataOutput()
    private let ar=ARSession()
    private var done:((String)->Void)?
    private var start=Double.infinity
    private var kind=""
    private var rows=["stream,pts,callback,width,height,thermal"]
    func begin(_ mode:String,completion:@escaping(String)->Void) {
        q.async {
            self.kind=mode;self.done=completion
            do{
                if mode.hasPrefix("ar"){
                    let config=ARWorldTrackingConfiguration()
                    guard let f=ARWorldTrackingConfiguration.supportedVideoFormats.first(where:{$0.framesPerSecond==60 && $0.imageResolution==CGSize(width:1920,height:1440)}) else{self.end("no format");return}
                    config.videoFormat=f
                    if mode != "arRGB" {config.frameSemantics = .sceneDepth}
                    if mode == "arLean" {config.isLightEstimationEnabled=false;config.worldAlignment = .gravity}
                    self.ar.delegateQueue=self.q
                    self.ar.delegate=self
                    self.ar.run(config,options:[.resetTracking,.removeExistingAnchors])
                } else {try self.setup()}
                self.start=nowHL()+3.0
                self.q.asyncAfter(deadline:.now()+18){[weak self=self] in self?.end(nil)}
            } catch {self.end(error.localizedDescription)}
        }
    }
    private func setup()throws{
        guard let device=AVCaptureDevice.default(.builtInLiDARDepthCamera,for:.video,position:.back),let f=modesFor(device).first(where:{$0.size.width==1920 && $0.size.height==1440 && $0.hz==60}) else{throw BenchError.invalid}
        let input=try AVCaptureDeviceInput(device:device)
        guard s.canAddInput(input) else{throw BenchError.invalid}
        s.addInput(input);s.sessionPreset = .inputPriority
        try device.lockForConfiguration()
        device.activeFormat=f.rgb;device.activeDepthDataFormat=f.depth
        let step=CMTime(value:1,timescale:60)
        device.activeVideoMinFrameDuration=step;device.activeVideoMaxFrameDuration=step
        device.unlockForConfiguration()
        v.alwaysDiscardsLateVideoFrames=true
        z.alwaysDiscardsLateDepthData=true;z.isFilteringEnabled=false
        guard s.canAddOutput(v) else{throw BenchError.io}
        s.addOutput(v)
        if let conn=v.connection(with:.video),conn.isVideoStabilizationSupported {conn.preferredVideoStabilizationMode = .off}
        v.setSampleBufferDelegate(self,queue:q)
        if kind=="avDepth" {
            guard s.canAddOutput(z) else{throw BenchError.io}
            s.addOutput(z);z.setDelegate(self,callbackQueue:q)
        }
        s.startRunning()
        if !s.isRunning {throw BenchError.io}
    }
    private func sample(_ tag:String,_ pts:Double,_ callback:Double,_ image:CVPixelBuffer){
        guard done != nil,callback>=start,callback<start+15,pts.isFinite else{return}
        rows.append("\(tag),\(pts),\(callback),\(CVPixelBufferGetWidth(image)),\(CVPixelBufferGetHeight(image)),\(ProcessInfo.processInfo.thermalState.rawValue)")
    }
    private func host(_ t:CMTime)->Double{
        guard let clk=s.synchronizationClock else{return .nan}
        return CMSyncConvertTime(t,from:clk,to:CMClockGetHostTimeClock()).seconds
    }
    func captureOutput(_ output:AVCaptureOutput,didOutput buffer:CMSampleBuffer,from connection:AVCaptureConnection){
        let t=CMClockGetTime(CMClockGetHostTimeClock()).seconds
        if let image=CMSampleBufferGetImageBuffer(buffer){sample("rgb",host(CMSampleBufferGetPresentationTimeStamp(buffer)),t,image)}
    }
    func depthDataOutput(_ output:AVCaptureDepthDataOutput,didOutput data:AVDepthData,timestamp:CMTime,connection:AVCaptureConnection){
        let t=CMClockGetTime(CMClockGetHostTimeClock()).seconds
        sample("depth",host(timestamp),t,data.depthDataMap)
    }
    func session(_ session:ARSession,didUpdate frame:ARFrame){
        let t=nowHL()
        sample("rgb",frame.timestamp,t,frame.capturedImage)
        if let depth=frame.sceneDepth {sample("depth",frame.timestamp,t,depth.depthMap)}
    }
    func session(_ session:ARSession,didFailWithError error:Error){end(error.localizedDescription)}
    func cancel(){q.async {self.end("Stopped")}}
    private func end(_ reason:String?){
        guard let fn=done else{return}
        done=nil
        if kind.hasPrefix("ar"){ar.pause();ar.delegate=nil}
        if s.isRunning {s.stopRunning()}
        v.setSampleBufferDelegate(nil,queue:nil);z.setDelegate(nil,callbackQueue:nil)
        var status=reason ?? "\(kind) · \(rows.count-1) samples"
        if reason==nil {
            let url=URL.documentsDirectory.appendingPathComponent("age-\(kind).csv")
            do {try rows.joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8)}
            catch {status=error.localizedDescription}
        }
        let result=status
        DispatchQueue.main.async{fn(result)}
    }
}
