import AVFoundation
import QuartzCore

// All marks are seconds on the Mac host clock, including Metal presentedTime.
// The shortest round trip bounds the initial offset error (before clock drift).
struct ClockFit {
    private(set) var offset=0.0,rtt=Double.infinity
    mutating func probe(_ begin:Double,_ phone:Double,_ end:Double) {
        let duration=end-begin
        guard duration>=0,duration<rtt,phone.isFinite else{return}
        rtt=duration;offset=(begin+end)*0.5-phone
    }
}

struct FrameTime {
    var capture:Double,callback:Double,sent:Double?,received:Double
    var syncRTT:Double?,sequence:Double?
    var inference=0.0,tracked=0.0,solved=0.0,draw=0.0

    func intervals(_ presented:Double)->[Double]? {
        let marks=[capture,callback,sent ?? callback,received,inference,tracked,solved,draw,presented]
        guard marks.allSatisfy({$0.isFinite}),presented>capture else{return nil}
        let parts=zip(marks,marks.dropFirst()).map{($1-$0)*1000}
        guard parts.allSatisfy({$0>=0}) else{return nil}
        return [(presented-capture)*1000]+parts
    }
}

struct LatencyWindow {
    var samples=[[Double]]()
    var syncRTT:Double?
    var invalid=0,missing=0,skipped=0
    mutating func append(_ trace:FrameTime,_ presented:Double) {
        syncRTT=trace.syncRTT
        guard let row=trace.intervals(presented) else {invalid+=1;return}
        if samples.count>=600 {samples.removeFirst()}
        samples.append(row)
    }
    var summary:String {
        guard !samples.isEmpty else{return invalid>0 ? "Timing unavailable · check clock sync":"Waiting for presentation…"}
        let names=["Total","Capture","Phone queue","USB","Queue + prep","Inference","Gesture","Main queue","Render → display"]
        func row(_ index:Int)->String {
            let sorted=samples.map{$0[index]}.sorted()
            func value(_ p:Double)->Double {sorted[Int(ceil(p*Double(sorted.count)))-1]}
            let label=names[index].padding(toLength:17,withPad:" ",startingAt:0)
            return label+String(format:"%6.2f  %6.2f",value(0.5),value(0.95))
        }
        var lines=["LATENCY · ms        P50     P95"]
        for i in names.indices where syncRTT != nil || (i != 2 && i != 3) {lines.append(row(i))}
        if let rtt=syncRTT {
            lines.append(String(format:"Sync RTT %.2f ms  ·  USB gaps %d",rtt*1000,missing))
        }
        lines.append("Shown \(samples.count)  ·  Busy \(skipped)  ·  Invalid \(invalid)")
        return lines.joined(separator:"\n")
    }
}

struct CaptureMode {
    static let target:Double=120
    let width:Int32
    let height:Int32
    let fps:Double
    let duration:CMTime

    init?(width:Int32,height:Int32,minRate:Double,maxRate:Double,shortest:CMTime) {
        guard minRate <= Self.target, maxRate>0, maxRate.isFinite,
              width>0,height>0,shortest.isNumeric,shortest.seconds>0 else {return nil}
        self.width=width
        self.height=height
        fps=min(maxRate,Self.target)
        // Preserve precise fractional durations such as 1001/120000.
        duration=maxRate<=Self.target ? shortest:CMTime(value:1,timescale:120)
    }

    // Prefer the fastest input. Among equal rates prefer 1080p, then
    // smaller formats before paying for unnecessary 4K transfers.
    private var priority:(Double,Int,Int64) {
        let pixels=Int64(width)*Int64(height)
        let fits=width<=1920 && height<=1080
        return (fps,fits ? 1:0,fits ? pixels : -pixels)
    }
    static func prefers(_ lhs:CaptureMode,_ rhs:CaptureMode)->Bool {
        lhs.priority>rhs.priority
    }
    static func best(_ device:AVCaptureDevice)->(AVCaptureDevice.Format,CaptureMode)? {
        var best:(AVCaptureDevice.Format,CaptureMode)?
        for format in device.formats {
            let d=format.formatDescription.dimensions
            for range in format.videoSupportedFrameRateRanges {
                guard let mode=CaptureMode(width:d.width,height:d.height,minRate:range.minFrameRate,
                        maxRate:range.maxFrameRate,shortest:range.minFrameDuration) else {continue}
                if let current=best, !prefers(mode,current.1) {continue}
                best=(format,mode)
            }
        }
        return best
    }
}
// The three clocks are independent. Only count completed work and frames
// actually presented by the compositor, not display-link callbacks.
final class LiveRates {
    private let lock=NSLock()
    private var counts=[0,0,0]
    private var timing=LatencyWindow()
    private var priorSequence:Double?
    private(set) var latency="Waiting for presentation…"
    func busy(){lock.lock();timing.skipped+=1;lock.unlock()}
    func sequence(_ current:Double) {
        lock.lock();defer {lock.unlock()}
        if let previous=priorSequence,current>previous+1,current-previous<1e7 {
            timing.missing+=Int(current-previous-1)
        }
        priorSequence=current
    }
    private var started=ProcessInfo.processInfo.systemUptime
    private var ms=0.0
    private var resolution=""
    private var target=0.0
    func configure(_ fps:Double){lock.lock();target=fps;lock.unlock()}
    func capture(_ w:Int,_ h:Int) {
        lock.lock();defer {lock.unlock()}
        resolution="\(w) × \(h)"
        counts[0]+=1
    }
    func track(_ seconds:Double){lock.lock();counts[1]+=1;ms+=seconds*1000;lock.unlock()}
    func present(_ trace:FrameTime?=nil,_ presented:Double=0){
        lock.lock();defer {lock.unlock()}
        counts[2]+=1
        if let trace {timing.append(trace,presented)}
    }
    func read(_ now:Double=ProcessInfo.processInfo.systemUptime)->(String,Double)? {
        lock.lock();defer {lock.unlock()}
        let dt=now-started
        guard dt>=0.95 else {return nil}
        let fps=counts.map{Double($0)/dt}
        let cost=counts[1]==0 ? "—":String(format:"%.2f ms",ms/Double(counts[1]))
        let goal=target>0 ? String(format:"Target %.0f FPS",target):"Auto"
        let text="\(resolution)   \(goal)   Inference \(cost)\n"+String(format:"Capture %.1f   Track %.1f   Render %.1f FPS",fps[0],fps[1],fps[2])
        latency=timing.summary
        timing=LatencyWindow()
        counts=[0,0,0];ms=0;started=now
        return (text,fps[0])
    }
}
