import Foundation
import simd

/// Camera-free test. The depth map describes the visible thin rim only.
/// The hand model supplies relative Z, exactly as for projected landmarks.
func testEdgePoses() {
    guard let k=MetricK(SIMD4<Float>(1550,1550,960,720)) else{return}
    let z:Float=0.72, width:Float=0.065, height:Float=0.084, thick:Float=0.026
    let rad=Float.pi/180
    let up=XYZ(0,-1,0)
    let confidence=[UInt8](repeating:2,count:256*192)
    let configs:[(Float,Float)]=[(1,960),(-1,960),(1,300),(-1,1620)]
    for (side,x) in configs {
        let center=k.unproject(V(x,720),z)
        let wrist=center-up*(0.565*height)
        let optical=90-side*atan2(center.x,center.z)/rad
        let ray=normalize(center)
        let rimN = -ray
        let rimA=normalize(cross(up,rimN))
        for (kind,yaw) in [("screen",Float(90)),("ray",optical)] {
            // The screen and ray sweeps coincide at the image center.
            if kind=="ray" && x==960 {continue}
            for sweep in [0,1,-1] {
                var estimator=EdgePalm()
                var sum=SIMD4<Float>.zero,peak=SIMD4<Float>.zero
                var valid=0
                let warm=36
                let frames=sweep==0 ? 1:61
                for frame in 0..<(warm+frames) {
                    let step=Float(max(0,frame-warm))
                    let theta=(yaw+Float(sweep)*(0.5*step-15))*rad
                    // Inward-facing palm normal. Left and right are mirrored.
                    let n=XYZ(side*sin(theta),0,-cos(theta))
                    let row=XYZ(cos(theta),0,side*sin(theta))
                    var joints=[XYZ](repeating:wrist,count:21)
                    for finger in 0..<4 {
                        let lateral=width*side*(0.5-Float(finger)/3)
                        let mcp=wrist+up*height+row*lateral
                        for j in 0..<4 {
                            joints[5+finger*4+j]=mcp+up*(Float(j)*0.021)
                        }
                    }
                    for j in 0..<4 {
                        let i=Float(j)
                        joints[1+j]=wrist+row*(side*(0.023+i*0.011))+up*(0.024+i*0.012)+n*0.004
                    }
                    let h=Hand(p:joints.map{k.project($0)},z:joints.map{($0.z-wrist.z)*k.fx/z})
                    let rim=z-0.5*width*abs(row.z)-0.5*thick*abs(n.z)
                    let depth=[Float](repeating:rim,count:256*192)
                    let raw=PalmFit(center:k.unproject(h.palm,rim),across:rimA,up:up,normal:rimN,quality:0.90)
                    let base=PalmContact(point:raw.center,normal:rimN,up:up,radius:0.031)
                    let result=depth.withUnsafeBufferPointer { d in
                        confidence.withUnsafeBufferPointer { q in
                            estimator.correct(base,raw,h,k,d.baseAddress!,q.baseAddress,side,thick,1+Double(frame)/60,false)
                        }
                    }
                    guard frame>=warm else{continue}
                    // Measure signed orientation. A 180 degree reversal must be visible.
                    let angle=acos(max(-1,min(1,dot(result.normal,n))))/rad
                    let target=center+n*(thick*0.5)
                    let px=distance(k.project(result.point),k.project(target))
                    let mm=distance(result.point,target)*1000
                    let measure=SIMD4<Float>(angle,px,mm,estimator.strength)
                    guard dot(result.normal,n).isFinite,angle.isFinite,px.isFinite,mm.isFinite,
                          estimator.strength.isFinite else{continue}
                    valid+=1
                    sum+=measure
                    peak=simd_max(peak,measure)
                }
                precondition(valid==frames && peak.x<2 && peak.y<7 && peak.z<8, "Side palm fixture failed")
                let m=sum/Float(max(1,valid))
                let mode=sweep==0 ? "static":sweep==1 ? "up":"down"
                let label=side>0 ? "L":"R"
                print("edge \(label) x\(Int(x)) \(kind) \(mode) \(valid)/\(frames)",String(format:"center %.1f° mean/max %.2f/%.2f° %.2f/%.2fpx %.2f/%.2fmm strength %.2f",yaw,m.x,peak.x,m.y,peak.y,m.z,peak.z,m.w))
            }
        }
    }
}
