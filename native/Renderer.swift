import MetalKit
import CoreVideo
import Foundation

struct Scene {
    var video:CVPixelBuffer?
    var faces:[Face]
    var fingers:[FingerSegment]=[]
    var ice=[SnowSprite]()
    static func preview(_ time:Double,_ mode:Mode = .crystal)->Scene {
        if mode == .snow {
            let art=SnowArt.preview(time)
            return Scene(faces:art.thread,ice:art.ice)
        }
        let t=Float(time)
        return Scene(faces:crystal(V(640,360),225,0.4+t*0.32,0.21*sin(t*0.5)+0.14))
    }
}
final class Renderer {
    let device:MTLDevice
    let pipeline:MTLRenderPipelineState
    let snowPipeline:MTLRenderPipelineState
    let occlusion:MTLRenderPipelineState
    let queue:MTLCommandQueue
    let blank:MTLTexture
    var cache:CVMetalTextureCache!
    init(_ device:MTLDevice,_ shader:URL) throws {
        self.device=device
        let lib=try device.makeLibrary(source:String(contentsOf:shader,encoding:.utf8),options:nil)
        let desc=MTLRenderPipelineDescriptor()
        desc.vertexFunction=lib.makeFunction(name:"project")
        desc.fragmentFunction=lib.makeFunction(name:"illuminate")
        let color=desc.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled=true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline=try device.makeRenderPipelineState(descriptor:desc)
        desc.vertexFunction=lib.makeFunction(name:"fingerQuad")
        desc.fragmentFunction=lib.makeFunction(name:"compositeFinger")
        occlusion=try device.makeRenderPipelineState(descriptor:desc)
        desc.vertexFunction=lib.makeFunction(name:"snowQuad")
        desc.fragmentFunction=lib.makeFunction(name:"snowLight")
        snowPipeline=try device.makeRenderPipelineState(descriptor:desc)
        queue=device.makeCommandQueue()!
        blank=device.makeTexture(descriptor:.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:1,height:1,mipmapped:false))!
        CVMetalTextureCacheCreate(nil,nil,device,nil,&cache)
    }
    @discardableResult
    func render(_ scene:Scene,to target:MTLTexture,drawable:CAMetalDrawable?=nil)->MTLCommandBuffer? {
        var video:CVMetalTexture?
        var width=1280,height=720
        if let image=scene.video {
            width=CVPixelBufferGetWidth(image);height=CVPixelBufferGetHeight(image)
            CVMetalTextureCacheCreateTextureFromImage(nil,cache,image,nil,.bgra8Unorm,width,height,0,&video)
        }
        let desc=MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture=target
        desc.colorAttachments[0].loadAction = .dontCare
        desc.colorAttachments[0].storeAction = .store
        guard let cmd=queue.makeCommandBuffer(),let enc=cmd.makeRenderCommandEncoder(descriptor:desc) else {return nil}
        enc.setRenderPipelineState(pipeline)
        var size=SIMD4<Float>(Float(target.width),Float(target.height),Float(width),Float(height))
        enc.setVertexBytes(&size,length:16,index:0)
        enc.setFragmentBytes(&size,length:16,index:0)
        var live:UInt32=video == nil ? 0:1
        enc.setFragmentBytes(&live,length:4,index:2)
        enc.setFragmentTexture(video.flatMap(CVMetalTextureGetTexture) ?? blank,index:0)
        let faces=scene.faces.isEmpty ? [Face(.zero,.zero)]:scene.faces
        faces.withUnsafeBytes {
            enc.setVertexBytes($0.baseAddress!,length:$0.count,index:1)
            enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:1)
        }
        enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:scene.faces.count+1)
        if !scene.ice.isEmpty {
            enc.setRenderPipelineState(snowPipeline)
            // Curved flakes need a subdivided strip. Keep the tiny fragments
            // on four vertices and each inline upload below Metal's 4 KiB limit.
            let maxCount=4095/MemoryLayout<SnowSprite>.stride
            var start=0
            while start<scene.ice.count {
                let curved=scene.ice[start].surface.w>0
                var end=start+1
                while end<scene.ice.count && end-start<maxCount && (scene.ice[end].surface.w>0)==curved {end+=1}
                scene.ice[start..<end].withUnsafeBytes {
                    enc.setVertexBytes($0.baseAddress!,length:$0.count,index:1)
                    enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:1)
                }
                enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:curved ? 110:4,instanceCount:end-start)
                start=end
            }
        }
        if video != nil && !scene.fingers.isEmpty {
            enc.setRenderPipelineState(occlusion)
            scene.fingers.withUnsafeBytes {
                enc.setVertexBytes($0.baseAddress!,length:$0.count,index:1)
                enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:1)
            }
            enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:scene.fingers.count)
        }
        enc.endEncoding()
        if let drawable {cmd.present(drawable)}
        cmd.addCompletedHandler { [video] _ in withExtendedLifetime(video){} }
        cmd.commit()
        return cmd
    }
}
