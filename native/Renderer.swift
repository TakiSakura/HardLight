import CoreGraphics
import MetalKit
import MetalPerformanceShaders
import CoreVideo
import Foundation

struct Scene {
    var video:CVPixelBuffer?
    var faces:[Face]
    var fingers:[FingerSegment]=[]
    var ice=[SnowSprite]()
    // Corresponding camera-space Z in metres at a, b and c. W=0 opts out.
    var facetDepth:[SIMD4<Float>]=[]
    var folding=false
    // CPU-projected 55×2 strips, one per leading, non-plate snowflake.
    // Each vertex is mirrored image XY, optical Z in metres and a validity flag.
    var snowMesh:[SIMD4<Float>]=[]
    var replaySize:V?
    var replayHands=[Hand]()
    var pinkCards=false
    static func preview(_ time:Double,_ mode:Mode = .crystal)->Scene {
        if mode == .spin {return SpinPreview.scene(time)}
        if mode == .cards {return cardPreview(time)}
        if mode == .spatial {return spatialPreview(time)}
        if mode.isSnow {
            let art=mode == .stack ? StackRig.preview(time):mode == .duo ? DuoRig.preview(time):SnowArt.preview(time)
            return Scene(faces:art.thread,ice:art.ice)
        }
        let t=Float(time)
        return Scene(faces:crystal(V(640,360),225,0.4+t*0.32,0.21*sin(t*0.5)+0.14))
    }
}
// The two opposite tips lie on the same screen-vertical line through
// the centre. The wrist drives yaw only, never pitch or roll.
enum SpinPreview {
    static func alignedSpoke(_ start:Float,_ progress:Float)->Float {
        // Choose the closest of six equivalent upright poses at pickup.
        start+(-Float.pi/2-start).remainder(dividingBy:Float.pi/3)*progress
    }
    static func crystal(_ center:V,_ pixels:Float,_ angle:Float,
                        _ focal:Float,_ principal:V,_ opacity:Float=1)->SnowSprite {
        // The signed yaw comes directly from SpinMomentum.
        var s=SnowSprite(center,pixels,-Float.pi/2,1,opacity)
        s.plate(axis:V(1,0),tilt:angle,radiusOverFocal:pixels/focal,principal:principal)
        s.orbit.w = -1
        return s
    }
    static func scene(_ time:Double)->Scene {
        let t=Float(time.truncatingRemainder(dividingBy:10))
        let origin=V(640,434),r:Float=204
        let spoke:Float = -1.36
        if t<1.30 {
            let v=V(cos(spoke),sin(spoke))*(r*(0.01+0.99*smooth(t/1.05)))
            let art=SnowArt.draw(origin+v,origin-v,r/2)
            return Scene(faces:art.thread,ice:art.ice)
        }
        let take=smooth((t-1.30)/0.32)
        let blend=smooth((t-1.43)/0.19)
        var wheel=SpinMomentum()
        for i in 0..<4 {
            let elapsed=t-1.88-0.44*Float(i)
            wheel.advance(i%2==0 ? 11:-11,min(0.22,elapsed))
            wheel.advance(nil,min(0.22,elapsed-0.22))
        }
        wheel.advance(nil,t-3.64)
        let point=origin+V(82*sin(1.15*(t-1.3)),-152+10*cos(t*1.8))*take
        let sprite=crystal(point,r*(1+0.06*take),wheel.angle,1080,V(640,360))
        if t>=9 {return Scene(faces:[],ice:SnowArt(ice:[sprite]).shatter(t-9).ice)}
        var scene=Scene(faces:[],ice:[sprite])
        if blend<1 {
            scene.ice[0].style.y=blend
            scene.ice.append(SnowSprite(point,sprite.radius,alignedSpoke(spoke,smooth((t-1.30)/0.13)),1,1-blend))
        }
        return scene
    }
}

private extension Scene {
    // A continuous six-second demonstration of a fan opening in depth
    // and rolling through a wrist turn. Use the same solids as live mode.
    static func cardPreview(_ time:Double)->Scene {
        let t=Float(time.truncatingRemainder(dividingBy:6))*(Float.pi/3)
        let spread:Float=0.5-0.5*cos(t)
        let fan=CardFan(5+Float(CardFan.limit-5)*spread)
        let origin=V(640,360)
        var cards=[SnowSprite]()
        for i in 0..<fan.count {
            let slot=fan.slot(i)
            let u=2*slot.fraction-1
            // Wider gestures bring more of the arc into view.
            let z:Float=0.71+0.35*spread-0.086*(1-u*u)+0.055*u*sin(t)
            let x:Float=640+u*(456+62*spread)+8*sin(t)
            let y:Float=222+u*u*(244+26*spread)+32*u*sin(t)
            // Show the reverse at rest, then roll each card around its
            // own long axis. The live fan still uses the measured palms.
            let flip=smooth((spread-0.10-0.18*abs(u))/0.36)
            let yaw:Float=0.25*u+0.32*sin(t)*(1-0.25*abs(u))+Float.pi*flip
            let r:Float=0.052/z
            var card=SnowSprite(V(x,y),1030*r,-Float.pi/2,1,slot.opacity)
            // Simulate two upright hands throughout the flip.
            card.plate(axis:V(1,0),tilt:yaw,radiusOverFocal:r,principal:origin)
            card.orbit.z=z/(0.71+0.35*spread)-1
            card.card(u,time,1,slot.layer)
            cards.append(card)
        }
        return Scene(faces:[],ice:cards)
    }

    // Camera-free preview. Interpolate in 3D and project each rigid
    // flake with its normal along the local tangent, as in live mode.
    static func spatialPreview(_ time:Double)->Scene {
        typealias P=SIMD3<Float>
        let t=Float(time.truncatingRemainder(dividingBy:12))
        let phase=t*(Float.pi/6)
        let open:Float=0.5-0.5*cos(phase*2)
        let yaw:Float=0.095*sin(phase*3)
        let a=P(-0.31,0.055,0.77-yaw)
        let d=P(0.31,0.055,0.77+yaw)
        let b=a+P(0.19,-0.21*open,-0.23*open)
        let c=d+P(-0.19,-0.21*open,-0.23*open)
        let origin=V(640,360)
        var flakes=[SnowSprite]()
        for i in 0...16 {
            let x=Float(i)/16,u=1-x
            let p=a*(u*u*u)+b*(3*u*u*x)+c*(3*u*x*x)+d*(x*x*x)
            let tangent=(b-a)*(u*u)+(c-b)*(2*u*x)+(d-c)*(x*x)
            let axis=V(tangent.x,tangent.y)
            let radius:Float=0.052/p.z
            let pixel=origin+V(p.x,p.y)*(1030/p.z)
            var flake=SnowSprite(pixel,1030*radius,-Float.pi/2)
            flake.plate(axis:normalize(axis),tilt:atan2(length(axis),tangent.z),radiusOverFocal:radius,principal:origin)
            flake.orbit.z=p.z/0.77-1
            flakes.append(flake)
        }
        return Scene(faces:[],ice:flakes)
    }
}

// The independent Stack diagnostic can still supply its original
// plate-only MetricOcclusion when compiling a temporary renderer.
protocol CrystalDepthBinding {
    func updateFoldProfile(_ labels:[UInt8]?)
    func bindCrystal(_ encoder:MTLRenderCommandEncoder,_ depths:[SIMD4<Float>],_ count:Int,_ folding:Bool)
}

final class Renderer {
    let device:MTLDevice
    let pipeline:MTLRenderPipelineState
    private let stack:StackPass
    private let realDepth:MetricOcclusion?
    private var lastSpatialFrame:MTLCommandBuffer?

    // Called on the same serial frame worker as render(). The GPU may
    // still hold the previous shared textures when the next pair arrives.
    func updateOcclusion(_ depth:UnsafePointer<Float>?,_ confidence:UnsafePointer<UInt8>?,_ referenceZ:Float,_ shield:[Float]?=nil,_ foldProfile:[UInt8]?=nil) {
        guard let realDepth else{return}
        if let prior=lastSpatialFrame {
            if prior.status != .completed && prior.status != .error {prior.waitUntilCompleted()}
            lastSpatialFrame=nil
        }
        realDepth.update(depth,confidence,referenceZ,shield)
        let crystal:AnyObject=realDepth
        (crystal as? CrystalDepthBinding)?.updateFoldProfile(foldProfile)
    }
    let snowPipeline:MTLRenderPipelineState
    private let metricSnowPipeline:MTLRenderPipelineState?
    let occlusion:MTLRenderPipelineState
    let queue:MTLCommandQueue
    let blank:MTLTexture
    var cache:CVMetalTextureCache!
    init(_ device:MTLDevice,_ shader:URL,spatial:Bool=false) throws {
        self.device=device
        let original=try String(contentsOf:shader,encoding:.utf8)
        let source:String
        if spatial {
            realDepth=try MetricOcclusion(device)
            source=try MetricOcclusion.source(original)
        } else {
            realDepth=nil
            source=original
        }
        let lib=try device.makeLibrary(source:source,options:nil)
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
        // The independent Stack diagnostic supplies a plate-only shader.
        if spatial,let vertex=lib.makeFunction(name:"metricSnowQuad"),
           let fragment=lib.makeFunction(name:"metricSnowLight") {
            desc.vertexFunction=vertex;desc.fragmentFunction=fragment
            metricSnowPipeline=try device.makeRenderPipelineState(descriptor:desc)
        } else {metricSnowPipeline=nil}
        stack=try StackPass(device,lib,desc)
        queue=device.makeCommandQueue()!
        blank=device.makeTexture(descriptor:.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:1,height:1,mipmapped:false))!
        CVMetalTextureCacheCreate(nil,nil,device,nil,&cache)
    }
    @discardableResult
    func render(_ scene:Scene,to target:MTLTexture,drawable:CAMetalDrawable?=nil)->MTLCommandBuffer? {
        var video:CVMetalTexture?
        var width=Int(scene.replaySize?.x ?? 1280),height=Int(scene.replaySize?.y ?? 720)
        if let image=scene.video {
            width=CVPixelBufferGetWidth(image);height=CVPixelBufferGetHeight(image)
            CVMetalTextureCacheCreateTextureFromImage(nil,cache,image,nil,.bgra8Unorm,width,height,0,&video)
        }
        let desc=MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture=target
        desc.colorAttachments[0].loadAction = .dontCare
        desc.colorAttachments[0].storeAction = .store
        guard let cmd=queue.makeCommandBuffer() else {return nil}
        var size=SIMD4<Float>(Float(target.width),Float(target.height),Float(width),Float(height))
        var plates=scene.ice.filter{$0.isPlate}
        var sprites=plates.isEmpty ? scene.ice:scene.ice.filter{!$0.isPlate}
        // The finish is local to this render. A paused recording can be
        // recoloured without changing its solver, stored poses or depth.
        if scene.pinkCards {
            for i in plates.indices where plates[i].isCard {plates[i].handoff.w=1}
            for i in sprites.indices where sprites[i].style.w==1 || sprites[i].style.w==2 {
                sprites[i].orbit.w=2
            }
        }
        if !plates.isEmpty && !stack.prepare(plates,cmd,size,realDepth) {return nil}
        guard let enc=cmd.makeRenderCommandEncoder(descriptor:desc) else {return nil}
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBytes(&size,length:16,index:0)
        enc.setFragmentBytes(&size,length:16,index:0)
        var live:UInt32=video == nil ? 0:1
        enc.setFragmentBytes(&live,length:4,index:2)
        enc.setFragmentTexture(video.flatMap(CVMetalTextureGetTexture) ?? blank,index:0)
        if let realDepth {
            let crystal:AnyObject=realDepth
            (crystal as? CrystalDepthBinding)?.bindCrystal(enc,scene.facetDepth,scene.faces.count,scene.folding)
        }
        // Draw the input skeleton behind the effect. Keep its instance IDs
        // separate from the facet-depth indices used by Crystal.
        let skeleton = !scene.replayHands.isEmpty
        if skeleton {
            var lines=[Face]()
            for hand in scene.replayHands {
                for j in 1...20 {
                    let parent = (j-1)%4==0 ? 0:j-1
                    lines.append(Face(hand.p[parent],hand.p[j],nil,-1))
                }
                for j in [5,9,13] {lines.append(Face(hand.p[j],hand.p[j+4],nil,-1))}
            }
            lines.withUnsafeBytes {
                enc.setVertexBytes($0.baseAddress!,length:$0.count,index:1)
                enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:1)
            }
            enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:lines.count+1)
        }
        let faces=scene.faces.isEmpty ? [Face(.zero,.zero)]:scene.faces
        faces.withUnsafeBytes {
            enc.setVertexBytes($0.baseAddress!,length:$0.count,index:1)
            enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:1)
        }
        let base=skeleton ? 1:0
        if scene.faces.count+1>base {
            enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,
                               instanceCount:scene.faces.count+1-base,baseInstance:base)
        }
        if !plates.isEmpty {
            realDepth?.bindComposite(enc,size,plates)
            stack.draw(enc,first:plates[0])
            enc.setFragmentTexture(video.flatMap(CVMetalTextureGetTexture) ?? blank,index:0)
        }
        var start=0
        let vertices=110
        let meshes=scene.snowMesh.count/vertices
        if let metricSnowPipeline,let realDepth,meshes>0,meshes<=sprites.count,
           meshes*vertices==scene.snowMesh.count {
            enc.setRenderPipelineState(metricSnowPipeline)
            realDepth.bind(enc,size)
            // Metal copies each inline block into the command buffer. Two
            // complete strips fit in 3520 bytes, leaving no shared geometry
            // for a later CPU frame to invalidate while this frame draws.
            let batch=4095/(vertices*MemoryLayout<SIMD4<Float>>.stride)
            while start<meshes {
                let end=min(meshes,start+batch)
                scene.snowMesh[(start*vertices)..<(end*vertices)].withUnsafeBytes {
                    enc.setVertexBytes($0.baseAddress!,length:$0.count,index:2)
                }
                sprites[start..<end].withUnsafeBytes {
                    enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:2)
                }
                enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:vertices,instanceCount:end-start)
                start=end
            }
        }
        let drewMesh=start>0
        if start<sprites.count {
            enc.setRenderPipelineState(snowPipeline)
            // Curved flakes need a subdivided strip. Keep the tiny fragments
            // on four vertices and each inline upload below Metal's 4 KiB limit.
            let maxCount=4095/MemoryLayout<SnowSprite>.stride
            while start<sprites.count {
                let curved=sprites[start].surface.w>0
                var end=start+1
                while end<sprites.count && end-start<maxCount && (sprites[end].surface.w>0)==curved {end+=1}
                sprites[start..<end].withUnsafeBytes {
                    enc.setVertexBytes($0.baseAddress!,length:$0.count,index:1)
                    enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:1)
                }
                enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:curved ? 110:4,instanceCount:end-start)
                start=end
            }
        }
        // A 2D finger pass would erase physically nearer geometry, even
        // with depth occlusion disabled. The mesh shader owns these pixels.
        if !drewMesh && video != nil && !scene.fingers.isEmpty {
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
        if realDepth != nil && (drewMesh || !plates.isEmpty || !scene.facetDepth.isEmpty) {lastSpatialFrame=cmd}
        return cmd
    }
}

// One common frame and three centre stamps. Draw in the same 174 × 244
// design grid, then sample the masks in card space through the full turn.
private enum CardPrint {
    static func make(_ device:MTLDevice)throws ->MTLTexture {
        let width=732,height=1200
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r8Unorm,width:width,height:height,mipmapped:true)
        desc.textureType = .type2DArray
        desc.arrayLength=4
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let texture=device.makeTexture(descriptor:desc),let queue=device.makeCommandQueue(),
              let cmd=queue.makeCommandBuffer() else {throw NSError(domain:"HardLight.CardPrint",code:1)}
        for layer in 0..<4 {
            guard let c=CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                                  space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue),
                  let bytes=c.data else {throw NSError(domain:"HardLight.CardPrint",code:1)}
            c.translateBy(x:CGFloat(width)/2,y:CGFloat(height)/2)
            c.scaleBy(x:CGFloat(width)/174,y:CGFloat(height)/244)
            c.setLineJoin(.round)
            func start(_ x:CGFloat,_ y:CGFloat) {c.move(to:CGPoint(x:x,y:y))}
            func line(_ x:CGFloat,_ y:CGFloat) {c.addLine(to:CGPoint(x:x,y:y))}
            func curve(_ x:CGFloat,_ y:CGFloat,_ a:CGFloat,_ b:CGFloat,_ u:CGFloat,_ v:CGFloat) {
                c.addCurve(to:CGPoint(x:u,y:v),control1:CGPoint(x:x,y:y),control2:CGPoint(x:a,y:b))
            }
            func finish(_ value:CGFloat=0.78,_ edge:CGFloat=1.1) {
                c.closePath()
                c.setFillColor(gray:value,alpha:1)
                c.setStrokeColor(gray:1,alpha:1)
                c.setLineWidth(edge)
                c.drawPath(using:.eoFillStroke)
            }
            if layer==0 {
                for y:CGFloat in [-1,1] {
                    c.saveGState()
                    c.scaleBy(x:1,y:y)
                    start(0,-117);curve(3,-111,6,-108,12,-106)
                    curve(5,-102,3,-97,0,-88)
                    curve(-3,-97,-5,-102,-12,-106)
                    curve(-6,-108,-3,-111,0,-117);finish(0.91)
                    for x:CGFloat in [-1,1] {
                        c.saveGState()
                        c.scaleBy(x:x,y:1)
                        // Horizontal rail, two swept fins, and the vertical rail.
                        start(5,-117);line(80,-117)
                        curve(74,-108,67,-101,54,-97)
                        curve(64,-112,56,-114,34,-114)
                        line(8,-114);finish(0.73,0.8)
                        start(81,-110);curve(72,-99,61,-96,55,-91)
                        curve(50,-87,50,-78,52,-66)
                        curve(58,-80,72,-80,81,-102);finish(0.76)
                        c.restoreGState()
                    }
                    c.restoreGState()
                }
                for x:CGFloat in [-1,1] {
                    c.saveGState()
                    c.scaleBy(x:x,y:1)
                    start(81,-91);line(81,91)
                    curve(78,84,72,77,68,74)
                    curve(75,70,77,65,77,49)
                    line(77,-49);curve(77,-65,75,-70,68,-74)
                    curve(72,-77,78,-84,81,-91);finish(0.75,0.8)
                    c.restoreGState()
                }
            } else {
                c.scaleBy(x:1.10,y:1)
                switch layer {
                case 1:
                    // A hollow lozenge with concave shoulders and a long point.
                    start(0,-71);curve(10,-46,18,-15,46,-17)
                    curve(28,5,13,1,0,70);curve(-13,1,-28,5,-46,-17)
                    curve(-18,-15,-10,-46,0,-71);c.closePath()
                    start(0,-44);curve(5,-29,10,-18,22,-10)
                    curve(10,-1,5,8,0,33);curve(-5,8,-10,-1,-22,-10)
                    curve(-10,-18,-5,-29,0,-44);finish(0.72,1.45)
                case 2:
                    // A floating kite between two upward curling horns.
                    start(0,-71);curve(4,-55,6,-40,14,-31)
                    curve(6,-26,4,-19,0,-9);curve(-4,-19,-6,-26,-14,-31)
                    curve(-6,-40,-4,-55,0,-71);finish(0.87,0.8)
                    start(0,70);curve(8,31,16,4,49,-8)
                    curve(32,-8,25,-12,20,-24)
                    curve(18,-19,18,-12,21,-6)
                    curve(11,3,4,16,0,27)
                    curve(-4,16,-11,3,-21,-6)
                    curve(-18,-12,-18,-19,-20,-24)
                    curve(-25,-12,-32,-8,-49,-8)
                    curve(-16,4,-8,31,0,70);finish(0.81,1)
                default:
                    // A straight spear over a broad, notched swallowtail.
                    start(0,-72);curve(3,-49,5,-31,12,-19)
                    curve(6,-17,3,-13,0,-7)
                    curve(-3,-13,-6,-17,-12,-19)
                    curve(-5,-31,-3,-49,0,-72);finish(0.89,0.8)
                    start(0,70);curve(5,30,16,11,45,4)
                    curve(35,1,27,-4,20,-10);curve(9,-7,4,0,0,10)
                    curve(-4,0,-9,-7,-20,-10);curve(-27,-4,-35,1,-45,4)
                    curve(-16,11,-5,30,0,70);finish(0.81,1)
                }
            }
            texture.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,slice:layer,
                            withBytes:bytes,bytesPerRow:width,bytesPerImage:width*height)
        }
        guard let blit=cmd.makeBlitCommandEncoder() else {throw NSError(domain:"HardLight.CardPrint",code:1)}
        blit.generateMipmaps(for:texture)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let error=cmd.error {throw error}
        return texture
    }
}

// The solid stack gets its own multisampled depth pass. Other modes
// and small debris still render directly to the drawable.
private final class StackPass {
    private let prints:MTLTexture
    private let mesh,cardMesh,glints,composite:MTLRenderPipelineState
    private let depth,readDepth:MTLDepthStencilState
    private let downsample:MPSImageBilinearScale
    private let device:MTLDevice
    private var buffers:Targets?

    private struct Targets {
        let color,depth,resolved,small,halo:MTLTexture
        let blur,cardBlur:MPSImageGaussianBlur

        init?(_ device:MTLDevice,_ w:Int,_ h:Int) {
            func texture(_ format:MTLPixelFormat,_ samples:Int=1,_ divisor:Int=1)->MTLTexture? {
                let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:max(1,w/divisor),height:max(1,h/divisor),mipmapped:false)
                if samples>1 {
                    d.textureType = .type2DMultisample
                    d.sampleCount=samples
                    d.storageMode = .memoryless
                    d.usage = .renderTarget
                } else {
                    d.storageMode = .private
                    d.usage=divisor==1 ? [.renderTarget,.shaderRead]:[.shaderRead,.shaderWrite]
                }
                return device.makeTexture(descriptor:d)
            }
            guard let c=texture(.bgra8Unorm,4),let z=texture(.depth32Float,4),
                  let r=texture(.bgra8Unorm),let s=texture(.bgra8Unorm,1,4),
                  let b=texture(.bgra8Unorm,1,4) else {return nil}
            color=c;depth=z;resolved=r;small=s;halo=b
            blur=MPSImageGaussianBlur(device:device,sigma:max(1.3,Float(h)*0.0036))
            cardBlur=MPSImageGaussianBlur(device:device,sigma:max(1.8,Float(h)*0.0064))
        }
    }

    init(_ device:MTLDevice,_ lib:MTLLibrary,_ base:MTLRenderPipelineDescriptor)throws {
        self.device=device
        prints=try CardPrint.make(device)
        downsample=MPSImageBilinearScale(device:device)
        let descriptor=MTLRenderPipelineDescriptor()
        descriptor.vertexFunction=lib.makeFunction(name:"stackVertex")
        descriptor.fragmentFunction=lib.makeFunction(name:"stackFacet")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        descriptor.rasterSampleCount=4
        mesh=try device.makeRenderPipelineState(descriptor:descriptor)
        descriptor.vertexFunction=lib.makeFunction(name:"cardVertex")
        cardMesh=try device.makeRenderPipelineState(descriptor:descriptor)
        descriptor.vertexFunction=lib.makeFunction(name:"cardGlintVertex")
        let blend=descriptor.colorAttachments[0]!
        blend.isBlendingEnabled=true
        blend.sourceRGBBlendFactor = .one
        blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
        blend.sourceAlphaBlendFactor = .one
        blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        glints=try device.makeRenderPipelineState(descriptor:descriptor)
        let ds=MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .lessEqual
        ds.isDepthWriteEnabled=true
        depth=device.makeDepthStencilState(descriptor:ds)!
        ds.isDepthWriteEnabled=false
        readDepth=device.makeDepthStencilState(descriptor:ds)!
        base.vertexFunction=lib.makeFunction(name:"stackScreen")
        base.fragmentFunction=lib.makeFunction(name:"stackLight")
        composite=try device.makeRenderPipelineState(descriptor:base)
    }

    func prepare(_ plates:[SnowSprite],_ cmd:MTLCommandBuffer,_ size:SIMD4<Float>,_ realDepth:MetricOcclusion?)->Bool {
        if buffers?.resolved.width != Int(size.x) || buffers?.resolved.height != Int(size.y) {
            buffers=Targets(device,Int(size.x),Int(size.y))
        }
        guard let b=buffers else {return false}
        let pass=MTLRenderPassDescriptor()
        let color=pass.colorAttachments[0]!
        color.texture=b.color
        color.loadAction = .clear
        color.clearColor=MTLClearColorMake(0,0,0,0)
        color.resolveTexture=b.resolved
        color.storeAction = .multisampleResolve
        pass.depthAttachment.texture=b.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth=1
        pass.depthAttachment.storeAction = .dontCare
        guard let enc=cmd.makeRenderCommandEncoder(descriptor:pass) else {return false}
        let cards=plates[0].isCard
        enc.setRenderPipelineState(cards ? cardMesh:mesh)
        enc.setDepthStencilState(depth)
        realDepth?.bind(enc,size)
        enc.setFragmentTexture(prints,index:3)
        var dims=size
        enc.setVertexBytes(&dims,length:16,index:0)
        // Up to 41 instances fit in one Metal inline parameter block.
        plates.withUnsafeBytes{enc.setVertexBytes($0.baseAddress!,length:$0.count,index:1)}
        // Each of the card's twenty perimeter segments has two face
        // triangles and two wall triangles.
        enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:cards ? 20*12:6*9*6*6,instanceCount:plates.count)
        if cards {
            enc.setRenderPipelineState(glints)
            enc.setDepthStencilState(readDepth)
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:6*(plates[0].handoff.w==1 ? 12:10),instanceCount:plates.count)
        }
        enc.endEncoding()
        downsample.encode(commandBuffer:cmd,sourceTexture:b.resolved,destinationTexture:b.small)
        (cards ? b.cardBlur:b.blur).encode(commandBuffer:cmd,sourceTexture:b.small,destinationTexture:b.halo)
        return true
    }

    func draw(_ enc:MTLRenderCommandEncoder,first:SnowSprite) {
        guard let b=buffers else {return}
        enc.setRenderPipelineState(composite)
        var cardLight:UInt32=first.isCard ? (first.handoff.w==1 ? 3:1):first.orbit.w<0 ? 2:0
        enc.setFragmentBytes(&cardLight,length:4,index:6)
        enc.setFragmentTexture(b.resolved,index:0)
        enc.setFragmentTexture(b.halo,index:1)
        enc.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
    }
}
