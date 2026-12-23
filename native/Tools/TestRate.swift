import AVFoundation
@main struct TestRate {
    static func main(){
        func mode(_ width:Int32,_ height:Int32,_ low:Double,_ high:Double)->CaptureMode? {
            CaptureMode(width:width,height:height,minRate:low,maxRate:high,shortest:CMTimeMakeWithSeconds(1/high,preferredTimescale:120000))
        }
        let a=mode(1920,1080,30,60)!, b=mode(1280,720,120,120)!
        let c=mode(1920,1080,30,240)!
        precondition(CaptureMode.prefers(b,a) && CaptureMode.prefers(c,b))
        precondition(c.duration==CMTime(value:1,timescale:120))
        precondition(mode(1280,720,240,240)==nil)
        precondition(mode(1920,1080,30,119.88)!.fps==119.88)
        let meter=LiveRates()
        let now=ProcessInfo.processInfo.systemUptime
        meter.configure(60)
        for _ in 0..<60 { meter.capture(1920,1080) }
        for _ in 0..<51 { meter.track(0.004) }
        for _ in 0..<40 { meter.present() }
        let sample=meter.read(now+1)!.0
        precondition(sample.contains("Capture 60.0   Track 51.0   Render 40.0") && sample.contains("4.00 ms"))
        precondition(meter.read(now+2)!.0.contains("Capture 0.0   Track 0.0   Render 0.0"))
        print("PASS: 60/120/240, fractional rates and measured throughput")
        for device in Camera.devices() {
            if let (_,mode)=CaptureMode.best(device){print(mode.width,mode.height,mode.fps)}
        }
    }
}
