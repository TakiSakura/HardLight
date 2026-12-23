import Foundation
import CoreVideo
import Metal
import simd

@main struct TestContact {
    static func main() throws {
        let image=buffer(320,240)
        let device=MTLCreateSystemDefaultDevice()!
        let renderer=try Renderer(device,URL(fileURLWithPath:"Light.metal"))
        let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:320,height:240,mipmapped:false)
        td.storageMode = .shared;td.usage = .renderTarget
        let texture=device.makeTexture(descriptor:td)!
        func pixels(_ faces:[Face],_ mask:[FingerSegment])->[UInt8] {
            let cmd=renderer.render(Scene(video:image,faces:faces,fingers:mask),to:texture)!
            cmd.waitUntilCompleted();precondition(cmd.status == .completed)
            var bytes=[UInt8](repeating:0,count:320*240*4)
            texture.getBytes(&bytes,bytesPerRow:320*4,from:MTLRegionMake2D(0,0,320,240),mipmapLevel:0)
            return bytes
        }
        func fill(_ center:Int) {
            CVPixelBufferLockBaseAddress(image,[])
            defer {CVPixelBufferUnlockBaseAddress(image,[])}
            let data=CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to:UInt32.self)
            for y in 0..<240 {
                let row=y*CVPixelBufferGetBytesPerRow(image)/4
                for x in 0..<320 {
                    let dx=x-center
                    let inside=abs(dx)<(y>=120 ? 10:6) && y>49
                    let grain=UInt32((dx*dx+7*y+dx*y+100000)%32)
                    data[row+319-x]=inside ? 0xFF996655+grain*0x010101 : 0xFF16212A
                }
            }
        }
        fill(106)
        let faces=[Face(V(25,85),V(265,85)),Face(V(25,145),V(265,145))]
        let bare=pixels([],[])
        let full=pixels(faces,[])
        func overlay(_ z:Float)->[UInt8] {
            pixels(faces,[FingerSegment(endpoints:SIMD4(106,61,106,199),profile:SIMD4(9,9,z,z))])
        }
        let front=overlay(0.12),back=overlay(-0.32)
        func diff(_ a:[UInt8],_ b:[UInt8],_ x:Int,_ y:Int)->Int {
            let i=(y*320+x)*4
            return abs(Int(a[i])-Int(b[i]))
        }
        precondition(diff(front,bare,106,85)<=2 && diff(full,bare,106,85)>15)
        precondition(diff(front,full,114,85)<=2 && diff(front,bare,114,145)<=2)
        precondition(diff(back,full,106,85)<=2)
        print("PASS: variable finger contour, mirrored input, light behind and in front")
        var track=ContactTrack()
        var old:Hand?
        var baseline=[Float](),refined=[Float]()
        for n in 0..<180 {
            let x=100+max(0,60-abs(n-90))*2
            fill(x)
            var p=Array(repeating:V(Float(x),150),count:21)
            p[5].x-=42;p[17].x+=42
            let noise=Float((n*17%7)-3)
            p[8]=V(Float(x)+noise+(n==56 ? 43:0),135)
            let hand=Hand(p:p,z:Array(repeating:0,count:21))
            old=hand.filtered(old,dt:1/60)
            CVPixelBufferLockBaseAddress(image,.readOnly)
            let result=track.refine(hand,frame:image,dt:1/60)
            CVPixelBufferUnlockBaseAddress(image,.readOnly)
            if n>20 {
                baseline.append(abs(old!.p[8].x-Float(x)))
                refined.append(abs(result.p[8].x-Float(x)))
            }
        }
        // A stationary high-contrast patch must not pin a rapidly moving finger.
        var moving=ContactTrack()
        fill(90)
        CVPixelBufferLockBaseAddress(image,.readOnly)
        for n in 0...9 {
            let x=Float(90+10*n)
            var p=Array(repeating:V(x,135),count:21)
            p[5].x-=42;p[17].x+=42
            let hand=Hand(p:p,z:Array(repeating:0,count:21))
            let result=moving.refine(hand,frame:image,dt:1/60)
            precondition(abs(result.p[8].x-x)<14)
        }
        CVPixelBufferUnlockBaseAddress(image,.readOnly)
        print("PASS: moving joints recover from a stationary texture")
        func mean(_ a:[Float])->Float {a.reduce(0,+)/Float(a.count)}
        print("Synthetic tip MAE (px), old / new:",mean(baseline),mean(refined),"peak:",baseline.max()!,refined.max()!);fflush(stdout)
        precondition(mean(refined)<mean(baseline) && refined.max()!<baseline.max()!)
    }
}
