import AVFoundation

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
    func present(){lock.lock();counts[2]+=1;lock.unlock()}
    func read(_ now:Double=ProcessInfo.processInfo.systemUptime)->(String,Double)? {
        lock.lock();defer {lock.unlock()}
        let dt=now-started
        guard dt>=0.95 else {return nil}
        let fps=counts.map{Double($0)/dt}
        let cost=counts[1]==0 ? "—":String(format:"%.2f ms",ms/Double(counts[1]))
        let goal=target>0 ? String(format:"Target %.0f FPS",target):"Auto"
        let text="\(resolution)   \(goal)   Inference \(cost)\n"+String(format:"Capture %.1f   Track %.1f   Render %.1f FPS",fps[0],fps[1],fps[2])
        counts=[0,0,0];ms=0;started=now
        return (text,fps[0])
    }
}
