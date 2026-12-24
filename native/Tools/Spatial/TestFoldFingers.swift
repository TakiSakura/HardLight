import Foundation
import simd

/// Crystal Fold should leave the gaps open while retaining the same
/// articulated centre depths. The fixture uses exact shield texel centres.
func testFoldFingers() {
    let k=MetricK(SIMD4(1550,1550,960,720))!
    let knuckles=[257,299,341,383]
    let fingers=[272,296,341,379]
    for mirror in [false,true] {
        func column(_ x:Int)->Int {mirror ? 639-x:x}
        func pixel(_ x:Int,_ y:Int)->V {
            (V(Float(column(x)),Float(y))+0.5)*3
        }
        var pts=[pixel(320,362),pixel(267,317),pixel(227,304),pixel(202,288),pixel(176,272)]
        for (root,x) in zip(knuckles,fingers) {
            pts += [pixel(root,235),pixel(x,175),pixel(x,127),pixel(x,92)]
        }
        let h=Hand(p:pts,z:[Float](repeating:0,count:21))
        let pose=PalmFit(center:k.unproject(h.palm,0.34),across:XYZ(1,0,0),
                         up:XYZ(0,-1,0),normal:XYZ(0,0,-1),quality:1)
        let joints=(0..<21).map{Float(0.34)-Float($0)*0.003}
        var normal=HandShield(),fold=HandShield()
        // 378 full-resolution pixels at 34 cm represent an 83 mm palm.
        normal.add(h,pose,k,side:0,jointZ:joints)
        fold.add(h,pose,k,side:0,jointZ:joints,folding:true)
        func z(_ mask:HandShield,_ x:Int,_ y:Int)->Float {
            mask.values[y*640+column(x)]
        }
        precondition(normal.foldProfile==nil)
        func tag(_ x:Int,_ y:Int)->UInt8 {fold.foldProfile![y*640+column(x)]}
        precondition(tag(320,298)==0 && tag(176,272)==1)
        // The metacarpal surface must neither shrink nor change depth.
        for y in stride(from:260,through:321,by:5) {
            for x in stride(from:298,through:342,by:4) {
                let depth=z(normal,x,y)
                precondition(depth>0 && abs(z(fold,x,y)-depth)<0.0001)
            }
        }
        // At the middle of the phalanx, the old index and middle finger
        // capsules overlapped. The same point must now expose the light.
        precondition(z(normal,284,151)>0 && z(fold,284,151)==0)
        precondition(z(fold,318,151)==0 && z(fold,360,151)==0)
        var width0=0,width1=0,tip0=0,tip1=0
        for (i,x) in fingers.enumerated() {
            let j=5+4*i
            let expected=(joints[j+1]+joints[j+2])*0.5
            for mask in [normal,fold] {
                precondition(abs(z(mask,x,151)-expected)<0.008)
                precondition(abs(z(mask,x,92)-joints[j+3])<0.008)
            }
            precondition(abs(z(fold,x,151)-expected)<0.0001 && tag(x,151)==255)
            precondition(abs(z(normal,x,151)-(expected-0.004))<0.0001)
            let grip=(j+3==12 || j+3==20)
            precondition(tag(x,92)==(grip ? 1:255))
            // The new cap starts 0.65 radii inside the landmark. At the
            // landmark itself the curved skin recedes just under 1 mm.
            let offset=z(fold,x,92)-joints[j+3]
            precondition(grip ? (-0.0021...0.0).contains(offset):(0.0...0.0011).contains(offset))
            if grip {precondition(tag(x,114)>1 && tag(x,114)<255)}
            let direction=i==0 ? -1:1
            func reach(_ mask:HandShield,_ y:Int,_ dx:Int,_ dy:Int)->Int {
                var n=0
                while n<22 && z(mask,x+(n+1)*dx,y+(n+1)*dy)>0 {n+=1}
                return n
            }
            let r0=reach(normal,151,direction,0),r1=reach(fold,151,direction,0)
            let t0=reach(normal,92,0,-1),t1=reach(fold,92,0,-1)
            precondition(r1>0 && r1<r0 && t1>0 && t1<t0)
            precondition(z(normal,x,86)>0 && z(fold,x,86)==0)
            width0+=r0;width1+=r1;tip0+=t0;tip1+=t1
        }
        // Allow for the one-texel quantization on each short radius.
        let widthRatio=Float(width1)/Float(width0)
        let tipRatio=Float(tip1)/Float(tip0)
        precondition((0.74...0.90).contains(widthRatio) && (0.17...0.47).contains(tipRatio))
        print("PASS Fold finger centres, gaps and palm, mirrored",mirror,
              "radius and tip extension vs default",widthRatio,tipRatio)
    }
}
