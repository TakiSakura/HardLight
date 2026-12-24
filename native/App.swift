import SwiftUI
import MetalKit
import AVFoundation

final class Display:NSObject,MTKViewDelegate {
    let engine:Renderer
    var spatialEngine:Renderer?
    // Use the real strip shader for the Snowflake and Spin previews, with
    // synthetic geometry only. This never opens a camera or USB session.
    private lazy var snowDemo:Renderer? = {
        guard let shader=Bundle.main.resourceURL?.appendingPathComponent("Light.metal") else{return nil}
        return try? Renderer(engine.device,shader,spatial:true)
    }()
    weak var viewport:MTKView?
    var scene:Scene? {
        didSet {
            changed=true
            // Live video drives presentation. Use the display timer for preview only.
            viewport?.isPaused=scene != nil
            if scene != nil {viewport?.draw()}
        }
    }
    var mode=Mode.crystal
    var pinkCards=false {
        didSet {
            guard oldValue != pinkCards,mode == .cards else{return}
            changed=true
            if viewport?.isPaused==true {viewport?.draw()}
        }
    }
    var previewStart=ProcessInfo.processInfo.systemUptime
    var occlude=true
    var rates:LiveRates?
    var timing:FrameTime?
    var changed=true
    var presented=false
    init(_ renderer:Renderer){engine=renderer}
    func mtkView(_ view:MTKView,drawableSizeWillChange size:CGSize){changed=true}
    func draw(in view:MTKView) {
        let draw=CACurrentMediaTime()
        guard scene==nil || changed,let target=view.currentDrawable else {return}
        changed=false
        let elapsed=ProcessInfo.processInfo.systemUptime-previewStart
        let demo=scene==nil && (mode == .snow || mode == .spin) ? snowDemo:nil
        var current:Scene
        if let scene {current=scene}
        else if demo != nil {current=mode == .spin ? SpinPreview.scene(elapsed):SnowPreview.scene(elapsed)}
        else {current=Scene.preview(elapsed,mode)}
        current.pinkCards = mode == .cards && pinkCards
        if !occlude {current.fingers=[]}
        if let rates,scene != nil {
            var trace=timing
            trace?.draw=draw
            target.addPresentedHandler { [trace] drawable in
                if drawable.presentedTime>0 {rates.present(trace,drawable.presentedTime)}
            }
        }
        // The regular engine never receives USB frames or LiDAR textures.
        let selected=demo ?? ((mode.usesLiDAR && scene != nil) ? (spatialEngine ?? engine):engine)
        let cmd=selected.render(current,to:target.texture,drawable:target)
        if !presented && CommandLine.arguments.contains("--smoke-test") {
            cmd?.waitUntilCompleted()
            presented=cmd?.status == .completed
        }
    }
}
struct Viewport:NSViewRepresentable {
    let display:Display
    func makeNSView(context:Context)->MTKView {
        let v=MTKView(frame:.zero,device:display.engine.device)
        display.viewport=v
        v.delegate=display;v.colorPixelFormat = .bgra8Unorm
        v.preferredFramesPerSecond=120
        return v
    }
    func updateNSView(_ view:MTKView,context:Context){}
}
private extension SnowPhase {
    var spinTitle:String {
        switch self {
        case .sweep: return "Hold"
        case .chain: return "Spin"
        default: return title
        }
    }
}

// Count hand contact separately from rotation. Coasting still contributes
// to the angle during a short tracking gap. Each catch starts at zero.
private struct SpinStats {
    private var counts=Array(repeating:0,count:SnowPhase.allCases.count)
    private var held=0,masked=0,reverseFrames=0
    private var peak:Float=0,previous:Float=0
    private var total:Double=0
    mutating func record(_ frame:SpatialFrame,_ phase:SnowPhase) {
        counts[phase.rawValue]+=1
        guard phase == .sweep || phase == .chain else {previous=0;return}
        if !frame.lost,frame.hands>0,!frame.scene.ice.isEmpty {
            held+=1
            if frame.masked {masked+=1}
        }
        guard frame.spinAngle.isFinite,frame.spinSpeed.isFinite else {return}
        peak=max(peak,frame.spinSpeed)
        let delta=previous-frame.spinAngle
        if delta<0 || frame.spinSpeed<0 {reverseFrames+=1}
        total+=Double(max(0,delta))
        previous=frame.spinAngle
    }
    var summary:String {
        let stages=SnowPhase.allCases.map{"\($0.spinTitle) \(counts[$0.rawValue])"}.joined(separator:"  ")
        let rotation=String(format:"peak counterclockwise %.2f rad/s  total %.1f°",peak,total*180/Double.pi)
        return "\(stages)  tracked holds \(held)  masked \(masked)  reverse frames \(reverseFrames)  \(rotation)"
    }
}

@MainActor final class Studio:ObservableObject {
    @Published var recording=false
    @Published var replaying=false
    @Published var paused=false
    @Published var loopTake=true
    @Published var speed=1.0
    @Published var takeLabel="No take"
    @Published var fileBusy=false
    @Published var labError:String?
    private var take:GestureTape?
    private var playback:Task<Void,Never>?
    private var singleStep=false
    var hasTake:Bool {(take?.frames.count ?? 0)>1 && !recording}
    private func describeTake() {
        guard let take else {takeLabel="No take";return}
        takeLabel=String(format:"%@  %.2f s  ·  %d frames",take.mode.rawValue,take.duration,take.frames.count)
    }
    func clearTake() {take=nil;describeTake()}
    func record() {
        if recording {endTake();return}
        guard active,!replaying,!fileBusy,let frame=display?.scene?.video else{return}
        var opts=spatialOptions
        opts.mode=mode;opts.swapped=swapped
        take=GestureTape(opts,CVPixelBufferGetWidth(frame),CVPixelBufferGetHeight(frame))
        recording=true
        takeLabel="REC  0.00 / 15 s"
        // The recording starts at the same gesture state as playback.
        reset()
    }
    private func endTake() {
        guard recording else{return}
        recording=false
        if !hasTake {clearTake()} else {describeTake()}
    }
    private func collect(_ t:Double,_ hands:[Hand],_ shoulder:ShoulderFrame?,_ data:Data) {
        guard recording else{return}
        if take?.append(t,hands,shoulder,data) != true {endTake();return}
        if let take,take.frames.count%6==0 {takeLabel=String(format:"REC  %.2f / 15 s",take.duration)}
    }
    func saveTake() {
        guard hasTake,let take,!fileBusy else{return}
        let panel=NSSavePanel()
        panel.nameFieldStringValue="HardLight-"+take.mode.rawValue+".hltake"
        panel.message="Includes landmarks and any depth maps, which may show people and surroundings. No color images."
        guard panel.runModal() == .OK,let url=panel.url else{return}
        fileBusy=true
        Task {
            defer {fileBusy=false}
            do {try await Task.detached(priority:.utility){try take.save(url)}.value}
            catch {labError=error.localizedDescription}
        }
    }
    func loadTake() {
        guard !recording,!fileBusy else{return}
        let panel=NSOpenPanel()
        panel.allowsMultipleSelection=false
        panel.message="Choose a HardLight gesture take (.hltake)"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        fileBusy=true
        Task {
            defer {fileBusy=false}
            do {
                let loaded=try await Task.detached(priority:.utility){try GestureTape.load(url)}.value
                take=loaded;describeTake()
            } catch {labError=error.localizedDescription}
        }
    }
    func stepTake(){paused=true;singleStep=true}
    func playTake() {
        guard let display,let take,hasTake,!fileBusy,let url=Bundle.main.url(forResource:"Light",withExtension:"metal") else{return}
        let restarting=replaying
        let cachedEngine=replaying ? display.spatialEngine:nil
        stop()
        if mode != take.mode {mode=take.mode}
        if !restarting {
            let h=take.header
            swapped=h.swapped
            spatialOptions=SpatialOptions(mode:mode,swapped:swapped,size:h.size,arc:h.arc,occlude:h.occlude,rapid:h.rapid)
        }
        replaying=true;active=true;paused=false;singleStep=false
        status="Preparing replay…"
        let ticket=token
        playback=Task { [weak self] in
            guard let self else{return}
            do {
                if take.mode.usesLiDAR {
                    if let cachedEngine {display.spatialEngine=cachedEngine}
                    else {
                        let device=display.engine.device
                        let engine=try await Task.detached {try Renderer(device,url,spatial:true)}.value
                        guard self.token==ticket else{return}
                        display.spatialEngine=engine
                    }
                }
                let size=V(Float(take.header.width),Float(take.header.height))
                repeat {
                    var options=self.spatialOptions
                    options.mode=take.mode;options.swapped=self.swapped
                    let solver=ReplaySolver(options)
                    var clock=0.0,last=CACurrentMediaTime()
                    for (i,input) in take.frames.enumerated() {
                        while true {
                            try Task.checkCancellation()
                            let now=CACurrentMediaTime()
                            if !self.paused {clock+=(now-last)*self.speed}
                            last=now
                            if self.singleStep {self.singleStep=false;clock=input.points.time;break}
                            if !self.paused && clock>=input.points.time {break}
                            try await Task.sleep(nanoseconds:self.paused ? 10_000_000:1_000_000)
                        }
                        options=self.spatialOptions
                        options.mode=take.mode;options.swapped=self.swapped
                        let frame=try await solver.step(input,size,options)
                        guard self.token==ticket else{return}
                        if let engine=display.spatialEngine {frame.upload(to:engine)}
                        display.scene=frame.scene
                        if self.spatialStage != frame.stage {self.spatialStage=frame.stage}
                        if let phase=frame.snowPhase,self.phase != phase {self.phase=phase}
                        if let stage=frame.crystalStage,self.stage != stage {self.stage=stage}
                        if self.diagram && (self.mode.isSpatialPair || self.mode == .snow) {
                            self.snowDiagram=frame.controls.count>=6
                            self.inset.update(frame.controls,frame.pose,frame.snowGuide,frame.snowProgress)
                        }
                        if i%5==0 || self.paused || i==take.frames.count-1 {
                            self.status=String(format:"%.2f / %.2f s   ·   %d / %d",input.points.time,take.duration,i+1,take.frames.count)
                        }
                    }
                    // Keep the final frame available for inspection.
                    if !self.loopTake {
                        self.paused=true
                        while self.paused && !self.singleStep {try await Task.sleep(nanoseconds:10_000_000)}
                    }
                } while self.token==ticket
            } catch is CancellationError {} catch {
                if self.token==ticket {self.stop(error.localizedDescription)}
            }
        }
    }
    let camera=Camera()
    private var spatial:SpatialSession?
    let inset=DepthInset()
    @Published var spatialOptions=SpatialOptions() {
        didSet {spatial?.configure(spatialOptions)}
    }
    @Published var diagram=true
    @Published var showTiming=false
    @Published var latency=""
    @Published var spatialStage=0
    private var diagramTime:Double = -1
    private var testFrames=0,testCurves=0,testMasked=0
    private let cardsLive=CommandLine.arguments.contains("--cards-live")
    private var cardsTest:Bool {cardsLive || CommandLine.arguments.contains("--cards-test")}
    private var cardFrames=0,cardMasks=0,cardMax=0
    private var cardRun=0,cardPrevious=0,cardStableMin:Int?
    private var cardWindow=[(time:Double,count:Int)]()
    private var cardPull=0,cardClose=0
    private var cardCounts:String {
        let low=cardStableMin.map {String($0)} ?? "n/a"
        return "Cards delivered \(testFrames)  fan frames \(cardFrames)  depth-masked fan frames \(cardMasks)  max cards \(cardMax)  stable min (6 frames) \(low)  peak change within 100 ms +\(cardPull) / -\(cardClose)"
    }
    private let crystalTest=CommandLine.arguments.contains("--crystal-test")
    private let snowTest=CommandLine.arguments.contains("--snow-test")
    private let spinTest=CommandLine.arguments.contains("--spin-test")
    private var spinStats=SpinStats()
    @Published var torsoReady=false
    @Published var snowDiagram=false
    private var chainFrames=0,bodyFrames=0,chainMask=0,chainBody=0,maxFlakes=0
    private var maxTravel:Float=0,maxDepth:Float=0
    private var testGuide=[XYZ]()
    private var fixedChecks=0,axisChanges=0
    private var turns=0,turnFrames=0,turnMasks=0,turnComplete=0
    private var axisAtPickup=0,axisFrames=0
    private var turning=false
    private var snowCounts:String {
        "Body \(bodyFrames) Chain \(chainFrames) fixed \(chainBody) compared \(fixedChecks) axis changes \(axisChanges) turns/complete \(turns)/\(turnComplete) turn frames/masked \(turnFrames)/\(turnMasks) axis at pickup \(axisAtPickup) axis frames \(axisFrames) masked \(chainMask) max flakes \(maxFlakes) travel/depth cm \(Int(maxTravel*100)) / \(Int(maxDepth*100))"
    }
    private var spatialTest:Bool {cardsTest || snowTest || spinTest || crystalTest || CommandLine.arguments.contains("--spatial-test")}
    private var testStages=Set<Int>(),testTwo=0,testContact=0
    private var foldFrames=0,foldDepth=0,foldHands=0,foldPaired=0
    func resize(_ amount:Int) {
        spatialOptions.size=max(80,min(150,spatialOptions.size+amount))
    }
    func bend(_ amount:Float) {
        spatialOptions.arc=min(2.5,max(0,spatialOptions.arc+amount))
    }
    let display:Display?
    @Published var status="Preparing tracking…"
    @Published var ready=false
    @Published var active=false
    @Published var pinkCards=UserDefaults.standard.bool(forKey:"PinkCards") {
        didSet {
            display?.pinkCards=pinkCards
            if !CommandLine.arguments.contains("--smoke-test") {
                UserDefaults.standard.set(pinkCards,forKey:"PinkCards")
            }
        }
    }
    @Published var mode=Mode.crystal {
        didSet {
            if oldValue.usesLiDAR != mode.usesLiDAR {
                stop(mode.usesLiDAR ? "Connect an unlocked iPhone by USB":"RGB camera ready")
                if !mode.usesLiDAR {refresh()}
            }
            display?.mode=mode
            display?.previewStart=ProcessInfo.processInfo.systemUptime
            reset()
        }
    }
    @Published var phase=SnowPhase.pinch
    var labels:[String] {
        if mode.isSpatialPair {return ["USB","Show palms","Spread",mode == .cards ? "Fan":"Spatial","Shatter"]}
        if mode == .spin {return SnowPhase.allCases.map{$0.spinTitle}}
        guard mode.isSnow else {return Stage.allCases.map{$0.title}}
        return SnowPhase.allCases.map { phase in
            if mode == .stack && phase == .sweep {return "Pull"}
            if mode == .stack && phase == .chain {return "Stack"}
            return phase.title
        }
    }
    var step:Int {mode.isSpatialPair ? spatialStage:(mode.isSnow ? phase.rawValue:stage.rawValue)}
    var instruction:String {
        if mode.usesLiDAR {
            if mode == .cards && !active {return "Choose Start USB, then spread your palms to add cards."}
            if mode == .spin && !active {return "Choose Start USB. Pinch and pull with both hands, then hold an open hand under the flake."}
            guard active else{return "Connect your iPhone 16 Pro Max by USB, unlock it and choose Start USB."}
            if spatialStage==0 {return "Keep HardLight Test open on the iPhone. The rear camera takes a few seconds to start."}
            if mode == .crystal {return stage.tip}
            if mode == .spin {
                switch phase {
                case .bloom: return "Release both pinches. Open one hand and lower it slightly to leave room above your fingertips."
                case .sweep: return "Turn your palm away and back. Both twists spin the flake counterclockwise as seen from above."
                case .chain: return "Twist again to keep it spinning longer. Hold still to let it coast or make a fist to shatter."
                default: return phase.tip
                }
            }
            if mode == .snow {
                if !torsoReady && (phase == .sweep || phase == .chain) {return "Keep both shoulders and your upper chest in the frame to anchor the curve."}
                if phase == .chain {return "Slide your palm sideways to extend or retract. Pause and make a fist to shatter."}
                return phase.tip
            }
            if mode == .cards {
                switch spatialStage {
                case 3: return "Spread your hands for more cards or bring them together for fewer. Make a right fist to shatter."
                case 4: return "Open both hands to start a new fan."
                default: return "Face both palms toward the camera and pull apart to add cards."
                }
            }
            if spatialStage==4 {return "Open both palms again to start a new row."}
            return spatialStage==3 ? "Turn either palm to bend the row. Make a right fist to shatter." : "Open both palms toward the camera, keep wrists visible and spread your hands apart."
        }
        if mode.isPairSnow && active {
            switch phase {
            case .bloom: return "Hold the flake with your open left palm. Keep your right hand in view."
            case .sweep where mode == .stack: return "Open your right palm beside the flake and pull right to grow the stack."
            case .sweep: return "Open your right palm near the flake, then pull to the right."
            case .chain where mode == .stack: return "Keep palms parallel for a straight row. Tilt either hand outward to bend its side. Pause and make a right fist to shatter."
            case .chain: return "Move both palms to steer. Pull back to retract. Close your right fist to shatter."
            default: return phase.tip
            }
        }
        if active {return mode.isSnow ? phase.tip:stage.tip}
        return mode.isSnow ? "Start the camera, pinch with both hands and pull apart to grow a snowflake.":"Start the camera and pinch with both hands to draw a thread of light."
    }
    var hint:String {
        if mode == .spin {
            if active && lost && phase != .burst {
                if phase == .pinch || phase == .draw {return "Keep both wrists and pinches in view."}
                return phase == .bloom ? "Show either open hand.":"Bring the same hand back into view."
            }
            if active && (phase == .sweep || phase == .chain) {
                return "The flake stays centered above your fingertips. Its axis stays vertical on screen as you tilt your wrist."
            }
            return "USB + LiDAR   ·   T tracking   ·   O occlusion   ·   Space resets"
        }
        if mode == .crystal {
            if active && lost && stage != .done {
                return stage == .transfer || stage == .hold ? "Bring the leading palm back into view.":"Keep both wrists and fingers in view."
            }
            let lead=swapped ? "Left":"Right"
            return lead+" leads   ·   Space resets   ·   T tracking   ·   O hand occlusion   ·   USB + LiDAR"
        }
        if mode == .snow {
            if active && lost && phase != .burst {
                return phase == .draw || phase == .pinch ? "Show both wrists and pinches.":"Bring the controlling palm back into view."
            }
            let anchor=active ? (snowDiagram ? "Arc locked":torsoReady ? "Torso ready":"Show shoulders"):"USB + LiDAR"
            return anchor+"   ·   D top view   ·   T tracking   ·   O occlusion   ·   Space resets"
        }
        if mode.usesLiDAR {return "Space resets   ·   [ ] size   ·   ← → bend   ·   D top view   ·   T tracking   ·   O occlusion"}
        if mode == .stack && !active {return "RGB only   ·   Use Spatial for USB + LiDAR   ·   No RGB saved"}
        if mode.isPairSnow {
            return lost ? "Show both wrists, left hand on the left and right hand on the right." :
                "Left holds · Right pulls · Space to reset · No RGB saved"
        }
        if lost && mode.isSnow {return phase == .pinch || phase == .draw ? "Keep both pinches in view.":"Bring an open hand back to the snowflake."}
        if lost && stage != .done {return stage == .hold || stage == .transfer ? "Bring your palm back into view.":"Keep both hands and wrists in view."}
        let hand=mode.isSnow ? "Either hand can catch the snowflake.":"Lead on the \(swapped ? "left":"right") of the mirrored view."
        return hand+"   ·   Space to reset.   ·   No RGB saved."
    }
    @Published var stage=Stage.pinch
    @Published var lost=false
    @Published var swapped=false
    @Published var occlude=true {didSet {display?.occlude=occlude}}
    @Published var devices=[AVCaptureDevice]()
    @Published var selected=""
    var token=0
    var timer:Timer?
    let testing=CommandLine.arguments.contains("--camera-test")
    init() {
        do {
            let resources=Bundle.main.resourceURL!
            guard let device=MTLCreateSystemDefaultDevice() else {throw StartError.unsupported}
            display=Display(try Renderer(device,resources.appendingPathComponent("Light.metal")))
            configurePreview()
            refresh()
            camera.warm(device,resources.appendingPathComponent("Landmarks.mlmodelc")) { error in
                DispatchQueue.main.async {
                    self.ready=error==nil
                    if self.spatialTest && self.ready {self.start();return}
                    if self.testing && self.ready {self.start();return}
                    if CommandLine.arguments.contains("--smoke-test") {
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
                            guard self.display?.presented==true && self.ready else {exit(2)}
                            print("Window rendered, tracking engine ready")
                            NSApp.terminate(nil)
                        }
                    }
                    self.status=error?.localizedDescription ?? "On-device tracking ready"
                }
            }
        }catch {display=nil;status=error.localizedDescription}
    }
    private func configurePreview() {
        showTiming=CommandLine.arguments.contains("--latency")
        display?.pinkCards=pinkCards
        if CommandLine.arguments.contains("--pink-preview") {mode = .cards;pinkCards=true}
        else if spinTest || CommandLine.arguments.contains("--spin-preview") {mode = .spin}
        else if snowTest {mode = .snow}
        else if crystalTest {mode = .crystal}
        else if cardsTest || CommandLine.arguments.contains("--cards-preview") {mode = .cards}
        else if spatialTest || CommandLine.arguments.contains("--spatial-preview") {mode = .spatial}
        else if CommandLine.arguments.contains("--crystal-preview") {mode = .crystal}
        else if CommandLine.arguments.contains("--snow-preview") {mode = .snow}
        else if CommandLine.arguments.contains("--duo-preview") {mode = .duo}
        else {mode = .stack}
    }
    var modeInfo:String {
        if mode.usesLiDAR {return "USB   ·   1920 × 1440 RGB + 256 × 192 LiDAR   ·   60 FPS"}
        guard let device=devices.first(where:{$0.uniqueID==selected}),
              let (_,mode)=CaptureMode.best(device) else { return "Target 120 FPS" }
        return String(format:"Target 120 FPS   ·   Camera mode %d × %d @ %.1f FPS",mode.width,mode.height,mode.fps)
    }
    func refresh(){
        devices=Camera.devices()
        if !devices.contains(where:{$0.uniqueID==selected}) {selected=devices.first?.uniqueID ?? ""}
    }
    func stop(_ message:String="On-device tracking ready"){
        endTake()
        playback?.cancel();playback=nil;replaying=false;paused=false
        if testing {print(message);fflush(stdout)}
        timer?.invalidate();timer=nil;display?.rates=nil;display?.timing=nil;latency=""
        spatial?.stop();spatial=nil;display?.spatialEngine=nil
        torsoReady=false;snowDiagram=false
        spatialStage=0;diagramTime = -1;inset.update([],"")
        token+=1;camera.stop();display?.scene=nil;active=false;lost=false;stage = .pinch;phase = .pinch;display?.previewStart=ProcessInfo.processInfo.systemUptime;status=message
    }
    func reset(){
        if replaying {playTake();return}
        stage = .pinch;phase = .pinch;lost=false
        if mode.usesLiDAR {
            torsoReady=false;snowDiagram=false
            spatialOptions.mode=mode;spatialOptions.swapped=swapped
            spatial?.reset();spatialStage=active && display?.scene != nil ? 1:0
            display?.scene=nil;inset.update([],"")
        } else {camera.reset(swapped,mode)}
    }
    private func startSpatial(_ ticket:Int) {
        guard let display,let resources=Bundle.main.resourceURL else{stop(StartError.unsupported.localizedDescription);return}
        spatialOptions.mode=mode;spatialOptions.swapped=swapped
        let session=SpatialSession()
        spatial=session
        display.rates=session.rates
        status="Waiting for wired iPhone…"
        spatialStage=0;diagramTime = -1
        timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self,self.token==ticket,self.spatialStage>0,let (text,_)=self.spatial?.rates.read() else {return}
                self.status=text
                self.latency=self.spatial?.rates.latency ?? ""
                if self.spatialTest {print(text);print(self.latency);fflush(stdout)}
            }
        }
        session.start(display.engine.device,resources,spatialOptions,deliver:{ [weak self] frame,engine in
            guard let self,self.token==ticket,self.mode.usesLiDAR else{return}
            // USB sessions survive a mode change. Reject the old mode's
            // queued frames before updating masks, counters or the inset.
            guard frame.cards == (self.mode == .cards),
                  frame.spin == (self.mode == .spin),
                  (frame.crystalStage != nil) == (self.mode == .crystal),
                  (frame.snowPhase != nil) == (self.mode == .snow || self.mode == .spin) else{return}
            if self.spatialStage==0 {
                self.status="USB connected   ·   RGB + LiDAR"
                if self.spatialTest && !self.cardsLive {
                    // Exercise real source teardown by changing to the RGB mode.
                    let seconds:Double=self.snowTest ? 60:((self.crystalTest || self.spinTest) ? 45:30)
                    DispatchQueue.main.asyncAfter(deadline:.now()+seconds) { [weak self] in
                        guard let self,self.token==ticket else{return}
                        self.mode = .stack
                        precondition(self.spatial==nil && !self.active && display.spatialEngine==nil && display.scene==nil)
                        if self.crystalTest {print("Fold frames",self.foldFrames,"paired",self.foldPaired,"depth",self.foldDepth,"hand mask",self.foldHands)}
                        if self.snowTest {print(self.snowCounts)}
                        if self.spinTest {print("Spin",self.testFrames,self.spinStats.summary)}
                        if self.cardsTest {print(self.cardCounts)}
                        print("USB test delivered",self.testFrames,"frames, geometry",self.testCurves,"masked",self.testMasked,"two hands",self.testTwo,"depth joints",self.testContact,"stages",self.testStages.sorted(),". Returned to Stack RGB with no USB session.")
                        fflush(stdout)
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){NSApp.terminate(nil)}
                    }
                }
            }
            if self.spatialTest {
                self.testFrames+=1
                if !frame.controls.isEmpty || !frame.scene.facetDepth.isEmpty || !frame.scene.snowMesh.isEmpty {self.testCurves+=1}
                if frame.hands==2 {self.testTwo+=1}
                if frame.cards {
                    self.testStages.insert(frame.stage)
                    let count=frame.stage==3 ? frame.scene.ice.filter({$0.isCard}).count:0
                    if count>0 {
                        self.cardFrames+=1
                        if frame.masked {self.cardMasks+=1}
                        self.cardMax=max(self.cardMax,count)
                    }
                    // Ignore the transient first card, short dropouts and predicted holds.
                    if count>0 && frame.hands==2 && frame.pose != "Hold" {
                        self.cardRun=count==self.cardPrevious ? self.cardRun+1:1
                        if self.cardRun==6 {self.cardStableMin=min(self.cardStableMin ?? count,count)}
                        let now=frame.captureTime
                        if let last=self.cardWindow.last,now<=last.time || now-last.time>0.050 {
                            self.cardWindow.removeAll(keepingCapacity:true)
                        }
                        self.cardWindow.removeAll{now-$0.time>0.100}
                        for sample in self.cardWindow {
                            self.cardPull=max(self.cardPull,count-sample.count)
                            self.cardClose=max(self.cardClose,sample.count-count)
                        }
                        self.cardWindow.append((now,count))
                    } else {
                        self.cardRun=0
                        self.cardWindow.removeAll(keepingCapacity:true)
                    }
                    self.cardPrevious=count
                    if self.testFrames%300==0 {print(self.cardCounts);fflush(stdout)}
                }
                if let stage=frame.crystalStage {self.testStages.insert(stage.rawValue)}
                if frame.spin,let phase=frame.snowPhase {
                    self.testStages.insert(phase.rawValue)
                    self.spinStats.record(frame,phase)
                    if self.testFrames%180==0 {print("Spin",self.testFrames,self.spinStats.summary);fflush(stdout)}
                } else if let phase=frame.snowPhase {
                    self.testStages.insert(phase.rawValue)
                    if frame.pose=="Torso" {self.bodyFrames+=1}
                    let hasAxis=frame.scene.ice.contains{$0.style.w == -2}
                    if frame.snowTransition {
                        if !self.turning {
                            self.turns+=1
                            if hasAxis {self.axisAtPickup+=1}
                        }
                        if hasAxis {self.axisFrames+=1}
                        self.turnFrames+=1
                        if frame.masked {self.turnMasks+=1}
                    } else if self.turning && phase == .chain {self.turnComplete+=1}
                    self.turning=frame.snowTransition
                    if phase != .chain {self.testGuide=[]}
                    if phase == .chain {
                        self.chainFrames+=1
                        if frame.pose=="Fixed" {
                            self.chainBody+=1
                            if self.testGuide.isEmpty {self.testGuide=frame.snowGuide}
                            else {
                                self.fixedChecks+=1
                                if self.testGuide != frame.snowGuide {self.axisChanges+=1}
                            }
                        }
                        if frame.masked {self.chainMask+=1}
                        self.maxFlakes=max(self.maxFlakes,frame.scene.snowMesh.count/110-(hasAxis ? 1:0))
                        self.maxTravel=max(self.maxTravel,frame.snowTravel)
                        let z=frame.controls.dropFirst(3).map{$0.z}
                        if let high=z.max(),let low=z.min() {self.maxDepth=max(self.maxDepth,high-low)}
                    }
                    if self.testFrames%180==0 {print("Snow",self.testFrames,phase.title,self.snowCounts);fflush(stdout)}
                }
                if frame.crystalStage == .fold {
                    self.foldFrames+=1
                    if frame.masked {self.foldDepth+=1}
                    if frame.masked && frame.shield != nil {self.foldHands+=1}
                    if frame.hands==2 {self.foldPaired+=1}
                }
                self.testContact+=frame.measuredJoints
                if !self.snowTest && !self.spinTest && !self.cardsTest && self.testFrames%300==0 {print("USB frames",self.testFrames,"paired hands",self.testTwo,"depth-masked",self.testMasked,"stages",self.testStages.sorted(),"Fold frames/depth/hand-mask",self.foldFrames,self.foldDepth,self.foldHands);fflush(stdout)}
                if frame.masked {self.testMasked+=1}
            }
            if let phase=frame.snowPhase {
                if self.phase != phase {self.phase=phase}
                if !frame.spin {
                    let calibrated=frame.pose=="Torso" || frame.pose=="Fixed"
                    if self.torsoReady != calibrated {self.torsoReady=calibrated}
                    if self.snowDiagram != (frame.controls.count>=6) {
                        self.snowDiagram=frame.controls.count>=6
                        if self.snowDiagram {self.diagramTime = -1}
                    }
                }
                if self.lost != frame.lost {self.lost=frame.lost}
            }
            if let current=frame.crystalStage {
                if self.stage != current {self.stage=current}
                if self.lost != frame.lost {self.lost=frame.lost}
            }
            if self.spatialStage != frame.stage {self.spatialStage=frame.stage}
            display.spatialEngine=engine
            frame.upload(to:engine)
            self.collect(frame.captureTime,frame.observations,frame.shoulder,frame.packet)
            display.timing=frame.timing
            display.scene=frame.scene
            let now=ProcessInfo.processInfo.systemUptime
            if self.mode.isSpatialPair || self.mode == .snow,self.diagram,now-self.diagramTime>0.031 {
                self.inset.update(frame.controls,frame.pose,frame.snowGuide,frame.snowProgress)
                self.diagramTime=now
            }
        },ended:{ [weak self] message in
            guard let self,self.token==ticket else{return}
            self.stop(message)
            if self.spatialTest {print(message);fflush(stdout);if !self.cardsLive {exit(3)}}
        })
        DispatchQueue.main.asyncAfter(deadline:.now()+25) { [weak self] in
            guard let self,self.token==ticket,self.spatialStage==0 else{return}
            self.stop("No USB frames. Unlock the iPhone and check HardLight Test.")
            if self.spatialTest {print(self.status);fflush(stdout);if !self.cardsLive {exit(4)}}
        }
    }
    func start(){
        guard ready,!active else{return}
        token+=1
        let ticket=token
        active=true;status="Starting camera…";stage = .pinch;lost=false
        if mode.usesLiDAR {startSpatial(ticket);return}
        AVCaptureDevice.requestAccess(for:.video){ allowed in
            DispatchQueue.main.async {
                guard ticket==self.token else {return}
                guard allowed else {self.stop(StartError.permission.localizedDescription);return}
                self.refresh()
                let metrics=LiveRates()
                self.display?.rates=metrics
                self.timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self=self] _ in
                    DispatchQueue.main.async {
                        guard let self,self.token==ticket,let (text,_)=metrics.read() else {return}
                        self.status=text
                        self.latency=metrics.latency
                        if self.testing {print(text);print(self.latency);fflush(stdout)}
                    }
                }
                if self.testing {
                    DispatchQueue.main.asyncAfter(deadline:.now()+14){
                        self.stop();NSApp.terminate(nil)
                    }
                }
                self.camera.start(self.selected,self.swapped,self.mode,metrics) { result in
                    DispatchQueue.main.async {
                        guard ticket==self.token else {return}
                        switch result {
                        case .failure(let e): self.stop(e.localizedDescription)
                        case .success(let s):
                            guard s.mode==self.mode else {return}
                            if self.phase != s.phase {self.phase=s.phase}
                            self.collect(s.timing.capture,s.observations,s.shoulder,Data())
                            self.display?.timing=s.timing
                            self.display?.scene=s.scene
                            if self.stage != s.stage {self.stage=s.stage}
                            if self.lost != s.lost {self.lost=s.lost}

                        }
                    }
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+12) {
                    if self.token==ticket && self.display?.scene==nil {self.stop("No frames received. Check the camera and try again.")}
                }
            }
        }
    }
}

struct TopView:NSViewRepresentable {
    let inset:DepthInset
    func makeNSView(context:Context)->DepthInset {inset}
    func updateNSView(_ view:DepthInset,context:Context){}
}

struct SpatialControls:View {
    @ObservedObject var app:Studio
    var body:some View {
        HStack(spacing:10) {
            Toggle("Top view",isOn:$app.diagram).keyboardShortcut("d",modifiers:[])
            Toggle("Fast follow",isOn:$app.spatialOptions.rapid).keyboardShortcut("t",modifiers:[])
            Spacer()
            if app.mode == .cards {
                Picker("Card colour",selection:$app.pinkCards) {
                    Text("Blue").tag(false)
                    Text("Pink").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width:122)
                .help("Change the card faces, backs, glow and particles without resetting the fan.")
                Divider().frame(height:14)
            }
            Text("Bend").foregroundStyle(.secondary)
            Button {app.bend(-0.25)} label:{Image(systemName:"chevron.left")}.keyboardShortcut(.leftArrow,modifiers:[])
            Text(String(format:"%.2f×",app.spatialOptions.arc)).monospacedDigit().frame(width:48)
            Button {app.bend(0.25)} label:{Image(systemName:"chevron.right")}.keyboardShortcut(.rightArrow,modifiers:[])
            Divider().frame(height:14)
            Text("Size").foregroundStyle(.secondary)
            Button {app.resize(-5)} label:{Image(systemName:"minus")}.keyboardShortcut("[",modifiers:[])
            Text("\(app.spatialOptions.size)%").monospacedDigit().frame(width:44)
            Button {app.resize(5)} label:{Image(systemName:"plus")}.keyboardShortcut("]",modifiers:[])
        }.toggleStyle(.switch).controlSize(.small).font(.callout)
    }
}

struct TakeBar:View {
    @ObservedObject var app:Studio
    var body:some View {
        HStack(spacing:10) {
            if app.replaying {
                Button {app.paused.toggle()} label:{Label(app.paused ? "Resume":"Pause",systemImage:app.paused ? "play.fill":"pause.fill")}
                Button {app.stepTake()} label:{Image(systemName:"forward.frame.fill")}.help("Advance one sample")
                Button {app.playTake()} label:{Image(systemName:"backward.end.fill")}.help("Restart with current settings")
                Picker("Speed",selection:$app.speed) {
                    ForEach([0.25,0.5,1.0],id:\.self){v in Text(String(format:"%g×",v)).tag(v)}
                }.labelsHidden().pickerStyle(.segmented).frame(width:158)
                Toggle("Loop",isOn:$app.loopTake).toggleStyle(.switch)
            } else {
                Button {app.record()} label:{
                    Label(app.recording ? "Finish":"Record",systemImage:app.recording ? "stop.fill":"record.circle")
                        .foregroundStyle(app.recording ? .red:.primary)
                }.disabled(!app.active || app.display?.scene?.video==nil && !app.recording || app.fileBusy || app.hasTake)
                 .help("Start a fresh gesture. Up to 15 seconds of landmarks and optional depth in memory. Clear the current take before recording again.")
                Button {app.playTake()} label:{Label("Replay",systemImage:"play.fill")}
                    .disabled(!app.hasTake || app.fileBusy).help("Stops live capture and runs the recorded inputs through the solver")
                Button {app.saveTake()} label:{Label("Save",systemImage:"square.and.arrow.down")}
                    .disabled(!app.hasTake || app.fileBusy)
                Button {app.loadTake()} label:{Label("Open",systemImage:"folder")}
                    .disabled(app.recording || app.fileBusy || app.hasTake)
                Button {app.clearTake()} label:{Image(systemName:"trash")}
                    .disabled(!app.hasTake || app.fileBusy).help("Clear the take in memory")
            }
            Text(app.fileBusy ? "Working…":app.takeLabel).font(.system(.callout,design:.monospaced))
                .foregroundStyle(app.recording ? .red:.secondary).lineLimit(1)
            Spacer()
            if !app.replaying {
                Text(app.mode.usesLiDAR ? "Joints + depth · No RGB":"Joints only · No RGB").foregroundStyle(.secondary)
                Toggle("Latency",isOn:$app.showTiming).toggleStyle(.switch).keyboardShortcut("l",modifiers:[])
            } else {Text("Recorded input · No camera").foregroundStyle(.secondary)}
        }.controlSize(.small).font(.callout)
        .alert("Gesture take",isPresented:Binding(get:{app.labError != nil},set:{if !$0 {app.labError=nil}})){
            Button("OK"){app.labError=nil}
        } message:{Text(app.labError ?? "")}
    }
}

struct StudioView:View {
    @StateObject private var app=Studio()
    private var ice:Color {
        if app.mode == .cards && app.pinkCards {return Color(red:1,green:0.59,blue:0.82)}
        return app.mode.usesLiDAR ? Color(red:0.37,green:0.95,blue:0.79):app.mode == .stack ? Color(red:0.76,green:0.71,blue:1):Color(red:0.41,green:0.86,blue:1)
    }
    var body:some View {
        VStack(spacing:0) {
            GeometryReader { bounds in
              let compact=bounds.size.width<1170
              HStack(spacing:compact ? 7:10) {
                if app.mode.usesLiDAR || bounds.size.width>=1020 {
                    Image(systemName:"diamond.tophalf.filled").font(.title).foregroundStyle(ice)
                }
                if !compact {Text("HardLight").font(.system(size:20,weight:.semibold))}
                Picker("Mode",selection:$app.mode) {
                    ForEach(Mode.allCases,id:\.self) {mode in Text(mode.rawValue).tag(mode)}
                }.labelsHidden().pickerStyle(.segmented).disabled(app.recording || app.replaying)
                 .controlSize(compact ? .small:.regular)
                 .frame(width:compact ? 478:532)
                 .help("Stack and Duo use RGB. Crystal, Snowflake, Spatial, Cards and Spin use iPhone RGB + LiDAR over USB.")
                Spacer(minLength:0)
                if app.mode.usesLiDAR {
                    Toggle("Depth occlusion",isOn:$app.spatialOptions.occlude)
                        .toggleStyle(.switch).controlSize(.small).keyboardShortcut("o",modifiers:[])
                    if !compact {Label("iPhone USB",systemImage:"cable.connector").foregroundStyle(.secondary)}
                } else {
                  Toggle("Finger occlusion",isOn:$app.occlude).toggleStyle(.switch).controlSize(.small)
                  if !app.devices.isEmpty {
                    Picker("Camera",selection:$app.selected){
                        ForEach(app.devices,id:\.uniqueID){ item in Text(item.localizedName).tag(item.uniqueID) }
                    }.labelsHidden().lineLimit(1).truncationMode(.middle)
                     .frame(minWidth:108,idealWidth:compact ? 130:180,maxWidth:compact ? 146:194).disabled(app.active)
                     .help(app.devices.first(where:{$0.uniqueID==app.selected})?.localizedName ?? "Camera")
                }
                Button {app.refresh()} label:{Image(systemName:"arrow.clockwise")}.disabled(app.active).help("Refresh cameras")
                }
                Button(app.replaying ? "Stop replay":app.mode.usesLiDAR ? (app.active ? "Stop USB":"Start USB"):(app.active ? "Stop camera":"Start camera")){
                    if app.active {app.stop()} else {app.start()}
                }.buttonStyle(.borderedProminent).tint(app.active ? .gray:ice).controlSize(.large).disabled(!app.ready)
              }.padding(.horizontal,compact ? 16:24).frame(maxWidth:.infinity,maxHeight:.infinity)
            }.frame(height:66)
            Divider()
            ZStack(alignment:.topLeading) {
                if let display=app.display {Viewport(display:display)}
                VStack(alignment:.leading,spacing:7) {
                    Text(app.replaying ? "REPLAY   /   "+app.mode.rawValue.uppercased():app.active ? (app.mode.usesLiDAR ? "LIVE   /   USB + LiDAR":app.mode == .stack ? "LIVE   /   STACK · RGB ONLY":"LIVE   /   MIRRORED"):"PREVIEW   /   METAL").tracking(1.4).foregroundStyle(ice)
                    if !app.active {Text(app.modeInfo)}
                    Text(app.status).foregroundStyle(.white.opacity(0.8))
                    if app.active && !app.replaying && app.showTiming && !app.latency.isEmpty {
                        Divider().frame(width:222)
                        Text(app.latency).lineSpacing(2).foregroundStyle(.white)
                    }
                }.font(.system(size:12,weight:.medium,design:.monospaced))
                 .padding(12).background(.black.opacity(0.44),in:RoundedRectangle(cornerRadius:9)).padding(20)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay(alignment:.topTrailing) {
                if (app.mode.isSpatialPair || app.mode == .snow) && app.active && app.diagram {
                    TopView(inset:app.inset).frame(width:248,height:136).padding(20).allowsHitTesting(false)
                        .opacity(app.mode == .snow && !app.snowDiagram ? 0:1)
                        .animation(app.snowDiagram ? .easeOut(duration:0.09):nil,value:app.snowDiagram)
                }
            }
            Divider()
            VStack(alignment:.leading,spacing:13) {
                TakeBar(app:app)
                if app.mode.isSpatialPair {SpatialControls(app:app)}
                HStack(spacing:8){
                    ForEach(Array(app.labels.enumerated()),id:\.offset){ i,label in
                        VStack(alignment:.leading,spacing:6){
                            Capsule().fill(app.active && i<=app.step ? ice:Color.white.opacity(0.12)).frame(height:2)
                            Text(label).font(.system(size:12,weight:.medium)).foregroundStyle(app.active && i==app.step ? ice:.secondary)
                        }
                    }
                }
                HStack {
                    VStack(alignment:.leading,spacing:6){
                        Text(app.instruction)
                            .font(.system(size:15,weight:.medium))
                        Text(app.hint)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if app.mode == .snow {
                        Toggle("Top view",isOn:$app.diagram).toggleStyle(.switch).controlSize(.small).keyboardShortcut("d",modifiers:[])
                    }
                    if app.mode == .crystal || app.mode == .snow || app.mode == .spin {
                        Toggle("Fast follow",isOn:$app.spatialOptions.rapid).toggleStyle(.switch)
                            .controlSize(.small).keyboardShortcut("t",modifiers:[])
                    }
                    if app.mode == .crystal {
                        Button("Swap hands"){app.swapped.toggle();app.reset()}
                    }
                    Button("Reset"){app.reset()}.keyboardShortcut(.space,modifiers:[]).disabled(!app.active || app.recording)
                }
            }.padding(.horizontal,24).padding(.vertical,14)
        }.background(Color(red:0.043,green:0.078,blue:0.124))
         .preferredColorScheme(.dark).frame(minWidth:980,minHeight:610)
         .onDisappear {app.stop()}
         .onReceive(NotificationCenter.default.publisher(for:AVCaptureDevice.wasDisconnectedNotification)){ note in
             if !app.replaying,!app.mode.usesLiDAR,let d=note.object as? AVCaptureDevice,d.uniqueID==app.selected {app.stop("Camera disconnected");app.refresh()}
         }
    }
}
final class Lifecycle:NSObject,NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification:Notification){NSApp.activate(ignoringOtherApps:true)}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
}
@main struct HardLight:App {
    @NSApplicationDelegateAdaptor(Lifecycle.self) var delegate
    var body:some SwiftUI.Scene {
        Window("HardLight",id:"studio"){StudioView()}.defaultSize(width:1180,height:830).windowStyle(.hiddenTitleBar)
    }
}
