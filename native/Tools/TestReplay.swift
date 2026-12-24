import Foundation
import Metal
import simd

@main struct TestReplay {
    static func hand(_ x:Float,_ side:Float)->Hand {
        var p=[V](repeating:V(x,820),count:21)
        for i in 0..<5 {
            for j in 0..<4 {p[1+4*i+j]=V(x+side*(2.5-Float(i))*46,640-Float(j)*42)}
        }
        return Hand(p:p,z:Array(repeating:0,count:21))
    }
    static func main() async throws {
        var fit=ClockFit()
        fit.probe(100,50,100.1)
        fit.probe(101,51.001,101.002)
        fit.probe(110,59,110.02)
        precondition(abs(fit.offset-50)<0.00001)
        let t=FrameTime(capture:0,callback:0.010,sent:0.012,received:0.025,syncRTT:fit.rtt,
                        inference:0.030,tracked:0.034,solved:0.035,draw:0.036)
        let parts=t.intervals(0.051)!
        precondition(abs(parts.dropFirst().reduce(0,+)-51)<0.001 && abs(parts[3]-13)<0.001)
        var window=LatencyWindow()
        for i in 0..<100 {window.append(t,0.051+Double(i)/1000)}
        window.append(t,0.001)
        precondition(window.invalid==1 && window.summary.contains("100.00  145.00"))
        print("PASS clock offset, stage sum, invalid rejection and p50/p95")
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        var packet=Data(repeating:0xab,count:SpatialDecoder.rgbBytes)
        let z=Array(repeating:Float(0.72),count:256*192)
        z.withUnsafeBytes{packet.append(contentsOf:$0)}
        withUnsafeBytes(of:SIMD4<Float>(1550,1550,960,720)){packet.append(contentsOf:$0)}
        packet.append(Data(repeating:2,count:256*192))
        let url=dir.appendingPathComponent("test.hltake")
        let device=MTLCreateSystemDefaultDevice()!
        let renderer=try Renderer(device,URL(fileURLWithPath:"Light.metal"),spatial:true)
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:960,height:720,mipmapped:false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        let texture=device.makeTexture(descriptor:desc)!
        for mode in Mode.allCases {
            let options=SpatialOptions(mode:mode)
            var take=GestureTape(options,1920,1440)
            let n=mode == .cards ? 180:6
            for i in 0..<n {
                let x:Float=Float(sin(Double(i)*0.07))*180
                var pair=[hand(460-x,1),hand(1460+x,-1)]
                if (80..<104).contains(i) {pair.removeLast()}
                precondition(take.append(1000+Double(i)/60,pair,nil,packet))
            }
            try take.save(url)
            let reopened=try GestureTape.load(url)
            precondition(reopened.frames.count==n && reopened.mode==mode)
            let a=ReplaySolver(options),b=ReplaySolver(options)
            var variant=options
            variant.rapid=false
            let c=ReplaySolver(variant)
            var changes=0
            for i in 0..<n {
                let frame=reopened.frames[i]
                precondition(frame.depth.count==(mode.usesLiDAR ? SpatialDecoder.depthBytes:0))
                let first=try await a.step(take.frames[i],V(1920,1440),options)
                let second=try await b.step(frame,V(1920,1440),options)
                precondition(first.scene.video==nil && first.controls==second.controls && first.scene.ice.map{$0.pose}==second.scene.ice.map{$0.pose})
                if mode == .cards {
                    let other=try await c.step(frame,V(1920,1440),variant)
                    if first.controls != other.controls {changes+=1}
                    if i==60 {
                        precondition(first.scene.ice.count>=3 && first.masked)
                        first.upload(to:renderer)
                        let cmd=renderer.render(first.scene,to:texture)!
                        await cmd.completed()
                        precondition(cmd.status == .completed)
                        var pixels=Array(repeating:UInt8(0),count:960*720*4)
                        texture.getBytes(&pixels,bytesPerRow:960*4,from:MTLRegionMake2D(0,0,960,720),mipmapLevel:0)
                        precondition(stride(from:0,to:pixels.count,by:4).filter{pixels[$0]>140}.count>300)
                    }
                }
            }
            if mode == .cards {
                precondition(changes>0)
                if let path=ProcessInfo.processInfo.environment["HL_SYNTHETIC_TAKE"] {
                    try take.save(URL(fileURLWithPath:path))
                }
            }
            print("PASS",mode.rawValue,n,"frames, deterministic replay, Fast follow differences",changes)
        }
        let data=try Data(contentsOf:url)
        for broken in [Data(data.dropLast()),Data(data.dropFirst()),data+Data([1])] {
            try broken.write(to:url)
            precondition((try? GestureTape.load(url))==nil)
        }
        print("PASS invalid take rejection")
    }
}
