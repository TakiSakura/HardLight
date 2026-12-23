import AppKit
import Metal
import CoreML
@main struct Verify {
    static func main() throws {
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        let device=MTLCreateSystemDefaultDevice()!
        let renderer=try Renderer(device,root.appendingPathComponent("Light.metal"))
        let tracker=try Tracker(device:device,url:root.appendingPathComponent("Landmarks.mlmodelc"))
        let input=buffer(224,224)
        CVPixelBufferLockBaseAddress(input,[])
        memset(CVPixelBufferGetBaseAddress(input),0,CVPixelBufferGetBytesPerRow(input)*224)
        CVPixelBufferUnlockBaseAddress(input,[])
        let provider=try MLDictionaryFeatureProvider(dictionary:["image":MLFeatureValue(pixelBuffer:input)])
        let result=try tracker.model.prediction(from:provider)
        precondition(result.featureValue(for:"points")?.multiArrayValue?.count==63)
        let folder=root.appendingPathComponent("HardLight.iconset")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for n in [16,32,64,128,256,512,1024] {
            let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:n,height:n,mipmapped:false)
            desc.usage = .renderTarget;desc.storageMode = .shared
            let texture=device.makeTexture(descriptor:desc)!
            let scene=Scene(faces:crystal(V(640,360),Float(244),0.68,0.18))
            let cmd=renderer.render(scene,to:texture)!
            cmd.waitUntilCompleted()
            if let error=cmd.error {throw error}
            var pixels=[UInt8](repeating:0,count:n*n*4)
            texture.getBytes(&pixels,bytesPerRow:n*4,from:MTLRegionMake2D(0,0,n,n),mipmapLevel:0)
            let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:4*n,bitsPerPixel:32)!
            let dest=rep.bitmapData!
            for y in 0..<n {for x in 0..<n {
                let i=4*(y*n+x)
                let q=max(abs(Float(x)+0.5-Float(n)/2)-Float(n)*0.256,0)
                let r=max(abs(Float(y)+0.5-Float(n)/2)-Float(n)*0.256,0)
                let alpha=clip(Float(n)*0.19-hypot(q,r)+0.5)
                for k in 0...3 {dest[i+k]=UInt8(alpha*Float(pixels[i+(k==3 ? 3:2-k)]))}
            }}
            if n==1024 {precondition(pixels.max()!>180 && pixels[0]<40)}
            for m in [16,32,128,256,512] where m==n || m*2==n {
                let name="icon_\(m)x\(m)"+(m==n ? "":"@2x")+".png"
                try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name))
            }
        }
        print("Verified Core ML prediction and Metal render on",device.name)
    }
}
