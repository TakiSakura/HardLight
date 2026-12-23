import SwiftUI
import MetalKit
import AVFoundation

final class Display:NSObject,MTKViewDelegate {
    let engine:Renderer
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
    var previewStart=ProcessInfo.processInfo.systemUptime
    var occlude=true
    var rates:LiveRates?
    var changed=true
    var presented=false
    init(_ renderer:Renderer){engine=renderer}
    func mtkView(_ view:MTKView,drawableSizeWillChange size:CGSize){changed=true}
    func draw(in view:MTKView) {
        guard scene==nil || changed,let target=view.currentDrawable else {return}
        changed=false
        var current=scene ?? Scene.preview(ProcessInfo.processInfo.systemUptime-previewStart,mode)
        if !occlude {current.fingers=[]}
        if let rates,scene != nil {
            target.addPresentedHandler { drawable in
                if drawable.presentedTime>0 {rates.present()}
            }
        }
        let cmd=engine.render(current,to:target.texture,drawable:target)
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
@MainActor final class Studio:ObservableObject {
    let camera=Camera()
    let display:Display?
    @Published var status="Preparing tracking…"
    @Published var ready=false
    @Published var active=false
    @Published var mode=Mode.crystal {
        didSet {
            display?.mode=mode
            display?.previewStart=ProcessInfo.processInfo.systemUptime
            reset()
        }
    }
    @Published var phase=SnowPhase.pinch
    var labels:[String] {mode == .snow ? SnowPhase.allCases.map{$0.title}:Stage.allCases.map{$0.title}}
    var step:Int {mode == .snow ? phase.rawValue:stage.rawValue}
    var instruction:String {
        if active {return mode == .snow ? phase.tip:stage.tip}
        return mode == .snow ? "Start the camera, pinch with both hands and pull apart to grow a snowflake.":"Start the camera and pinch with both hands to draw a thread of light."
    }
    var hint:String {
        if lost && mode == .snow {return phase == .pinch || phase == .draw ? "Keep both pinches in view.":"Bring an open hand back to the snowflake."}
        if lost && stage != .done {return stage == .hold || stage == .transfer ? "Bring your palm back into view.":"Keep both hands and wrists in view."}
        let hand=mode == .snow ? "Either hand can catch the snowflake.":"Lead on the \(swapped ? "left":"right") of the mirrored view."
        return hand+"   ·   Space to reset.   ·   No recording."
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
        if CommandLine.arguments.contains("--snow-preview") {mode = .snow}
    }
    var modeInfo:String {
        guard let device=devices.first(where:{$0.uniqueID==selected}),
              let (_,mode)=CaptureMode.best(device) else { return "Target 120 FPS" }
        return String(format:"Target 120 FPS   ·   Camera mode %d × %d @ %.1f FPS",mode.width,mode.height,mode.fps)
    }
    func refresh(){
        devices=Camera.devices()
        if !devices.contains(where:{$0.uniqueID==selected}) {selected=devices.first?.uniqueID ?? ""}
    }
    func stop(_ message:String="On-device tracking ready"){
        if testing {print(message);fflush(stdout)}
        timer?.invalidate();timer=nil;display?.rates=nil
        token+=1;camera.stop();display?.scene=nil;active=false;lost=false;stage = .pinch;phase = .pinch;display?.previewStart=ProcessInfo.processInfo.systemUptime;status=message
    }
    func reset(){stage = .pinch;phase = .pinch;lost=false;camera.reset(swapped,mode)}
    func start(){
        token+=1
        let ticket=token
        active=true;status="Starting camera…";stage = .pinch;lost=false
        AVCaptureDevice.requestAccess(for:.video){ allowed in
            DispatchQueue.main.async {
                guard ticket==self.token else {return}
                guard allowed else {self.stop(StartError.permission.localizedDescription);return}
                self.refresh()
                let metrics=LiveRates()
                self.display?.rates=metrics
                self.timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self,self.token==ticket,let (text,_)=metrics.read() else {return}
                        self.status=text
                        if self.testing {print(text);fflush(stdout)}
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

private let ice=Color(red:0.41,green:0.86,blue:1)
struct StudioView:View {
    @StateObject private var app=Studio()
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:14){
                Image(systemName:"diamond.tophalf.filled").font(.title).foregroundStyle(ice)
                Text("HardLight").font(.system(size:20,weight:.semibold))
                Picker("Mode",selection:$app.mode) {
                    ForEach(Mode.allCases,id:\.self) {mode in Text(mode.rawValue).tag(mode)}
                }.labelsHidden().pickerStyle(.segmented).frame(width:196).help("Switch mode and reset the gesture")
                Spacer()
                Toggle("Finger occlusion",isOn:$app.occlude).toggleStyle(.switch).controlSize(.small)
                if !app.devices.isEmpty {
                    Picker("Camera",selection:$app.selected){
                        ForEach(app.devices,id:\.uniqueID){ item in Text(item.localizedName).tag(item.uniqueID) }
                    }.labelsHidden().frame(maxWidth:220).disabled(app.active)
                }
                Button {app.refresh()} label:{Image(systemName:"arrow.clockwise")}.disabled(app.active).help("Refresh cameras")
                Button(app.active ? "Stop camera":"Start camera"){
                    if app.active {app.stop()} else {app.start()}
                }.buttonStyle(.borderedProminent).tint(app.active ? .gray:ice).controlSize(.large).disabled(!app.ready)
            }.padding(.horizontal,24).frame(height:66)
            Divider()
            ZStack(alignment:.topLeading) {
                if let display=app.display {Viewport(display:display)}
                VStack(alignment:.leading,spacing:7) {
                    Text(app.active ? "LIVE   /   MIRRORED":"PREVIEW   /   METAL").tracking(1.4).foregroundStyle(ice)
                    if !app.active {Text(app.modeInfo)}
                    Text(app.status).foregroundStyle(.white.opacity(0.8))
                }.font(.system(size:12,weight:.medium,design:.monospaced))
                 .padding(12).background(.black.opacity(0.44),in:RoundedRectangle(cornerRadius:9)).padding(20)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            Divider()
            VStack(alignment:.leading,spacing:13) {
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
                    if app.mode == .crystal {Button("Swap hands"){app.swapped.toggle();app.reset()}}
                    Button("Reset"){app.reset()}.keyboardShortcut(.space,modifiers:[]).disabled(!app.active)
                }
            }.padding(.horizontal,24).padding(.vertical,19)
        }.background(Color(red:0.043,green:0.078,blue:0.124))
         .preferredColorScheme(.dark).frame(minWidth:980,minHeight:610)
         .onDisappear {app.stop()}
         .onReceive(NotificationCenter.default.publisher(for:AVCaptureDevice.wasDisconnectedNotification)){ note in
             if let d=note.object as? AVCaptureDevice,d.uniqueID==app.selected {app.stop("Camera disconnected");app.refresh()}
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
