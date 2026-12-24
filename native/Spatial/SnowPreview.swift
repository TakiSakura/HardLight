import Foundation
import simd

// Deterministic hand-free demonstration of the same transition as USB.
// The blank drawable uses a 1280 x 720 camera chart in Renderer.
enum SnowPreview {
    static func scene(_ time:Double)->Scene {
        let t=Float(time.truncatingRemainder(dividingBy:6))
        let k=MetricK(SIMD4(1080,1080,1280,360))!
        let z:Float=0.72
        let origin=V(265,421)
        let angle:Float = -1.39
        let radius:Float=158
        let body=SnowBody(front:XYZ(0,0.065,0.95),right:XYZ(1,0,0),halfWidth:0.21)
        let seed=SnowSprite(origin,radius,angle)
        let start:Float=1.45
        var scene=Scene(faces:[])
        if t<start {
            let span=0.014+0.986*smooth(t/1.0)
            let ray=V(cos(angle),sin(angle))*radius*span
            let art=SnowArt.draw(origin+ray,origin-ray,0.5*radius)
            scene.faces=art.thread
            if let flake=art.ice.first {
                SpatialSnow.compose([SnowPatch.flat(flake,k,z,z)],k,nil,&scene)
            }
        } else {
            var orbit=SnowOrbit(seed,k,body,z,V(radius,0),Double(start),sweep:V(repeating:z))
            // Begin pulling as soon as the palm crosses the edge.
            let pull=0.008+0.12*smooth((t-start)/0.35)+0.308*smooth((t-start)/1.48)-0.23*smooth((t-3.02)/0.60)+0.30*smooth((t-3.66)/0.70)
            let row=orbit.render(pull,k,Double(t))
            SpatialSnow.compose(row,k,t>=4.65 ? t-4.65:nil,&scene,axis:orbit.axis)
        }
        return scene
    }
}
