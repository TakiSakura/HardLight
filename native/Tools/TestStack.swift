import Foundation
import CoreVideo
import Metal
import simd

private enum Pose {case pinch,open,fist}

// Palm centers and widths are in mirrored 1920 x 1080 camera pixels.
private func hand(_ center:V,_ pose:Pose = .open,tilt:Float=0,scale:Float=1)->Hand {
    var p=Array(repeating:center,count:21)
    p[0]+=V(0,80)
    for finger in 0..<4 {
        let base=5+4*finger
        let x=(Float(finger)/3-0.5)*100
        p[base]+=V(x,-20)
        p[base+1]+=V(x,-51)
        p[base+2]+=V(x,-74)
        p[base+3]+=V(x,pose == .fist ? 20:-110)
    }
    if pose == .pinch {p[4]+=V(-3,0);p[8]=center+V(3,0)}
    if pose == .open {p[4]+=V(80,25)}
    for i in p.indices {
        let d=(p[i]-center)*scale
        p[i]=center+V(d.x*cos(tilt)-d.y*sin(tilt),d.x*sin(tilt)+d.y*cos(tilt))
    }
    return Hand(p:p,z:Array(repeating:0,count:21))
}

@main struct TestStack {
    private static func checkRow(_ row:[SnowSprite],_ left:V,_ right:V,_ flat:Bool=true) {
        let axis=normalize(right-left),up=V(axis.y,-axis.x)
        let crown=row[row.count/2]
        let chord=length(right-left)
        precondition(row.count>=3 && row.count%2==1)
        precondition(distance(row[0].center,left)<1 && distance(row.last!.center,right)<1)
        let rise=dot(crown.center-(left+right)*0.5,up)
        precondition(flat ? abs(rise)<1 : rise>1)
        precondition(abs(dot(crown.center-left,axis)-chord/2)<1)
        precondition(distance(crown.surface.lowHalf,axis)<0.002)
        // Undo the pinhole projection and compare the physical normal used
        // by the shader with the 3D line joining the two outer centers.
        func world(_ plate:SnowSprite)->SIMD3<Float> {
            let xy=plate.orbit.lowHalf*(1+plate.orbit.z)
            let focal=plate.radius/plate.surface.z
            return SIMD3(xy.x,xy.y,focal*plate.orbit.z)
        }
        let xy=crown.surface.lowHalf*sin(crown.style.z)
        let normal=SIMD3(xy.x,xy.y,cos(crown.style.z))
        precondition(distance(normal,normalize(world(row.last!)-world(row[0])))<0.002)
        var previous:Float = -1,angle:Float=Float.pi
        for plate in row {
            let offset=plate.center-left
            let along=dot(offset,axis)
            precondition(along>previous && dot(offset,up) > -1)
            precondition(plate.isPlate && (0...1).contains(plate.style.x))
            precondition(angle+0.00001>=plate.style.z)
            if flat {
                precondition(abs(dot(offset,up))<1)
                precondition(abs(plate.style.z-crown.style.z)<0.001)
                precondition(distance(plate.surface.lowHalf,axis)<0.002)
            }
            previous=along;angle=plate.style.z
        }
    }

    private static func checkOpening() {
        let left=V(245,550),right=V(1675,550),seed=SnowSprite(left,195,-Float.pi/2)
        let viewport=V(1920,1080)
        func row(_ a:Float,_ b:Float,_ roll:Float=0,_ scale:Float=1)->[SnowSprite] {
            let pair=DuoPair([hand(left,tilt:a+roll),hand(right,tilt:b+roll,scale:scale)])!
            let body=ShoulderFrame(center:(left+right)*0.5,axis:V(cos(roll),sin(roll)),span:560)
            var rig=StackRig(seed,viewport,0)
            rig.steer(pair,body,1)
            return rig.pose(left,right,1,90).ice
        }
        func height(_ row:[SnowSprite])->Float {left.y-row.map{$0.center.y}.min()!}
        let straight=row(0,0)
        let half=row(-0.43,0.43),full=row(-0.86,0.86)
        let asym=row(-0.86,0),mirror=row(0,0.86)
        for r in [straight,row(0.47,0.47),row(-0.04,0.05),row(-3.12,3.12)] {
            checkRow(r,left,right)
            precondition(abs(r[0].style.z-Float.pi/2)>0.08)
        }
        for r in [half,full,asym,mirror] {checkRow(r,left,right,false)}
        precondition(height(half)>50 && height(full)>height(half)+50)
        let mid=asym.count/2
        precondition(asym[0].style.z-asym[mid].style.z>0.4)
        precondition(abs(asym.last!.style.z-asym[mid].style.z)<0.001)
        precondition(abs(mirror.first!.style.z-mirror[mid].style.z)<0.001)
        precondition(mirror[mid].style.z-mirror.last!.style.z>0.4)
        precondition(asym.min{$0.center.y<$1.center.y}!.center.x<viewport.x*0.46)
        for (l,r) in zip(asym,mirror.reversed()) {
            precondition(abs(l.center.y-r.center.y)<0.01)
        }
        let rolled=row(-0.86,0,0.32)
        for (a,b) in zip(asym,rolled) {
            precondition(distance(a.center,b.center)<0.01 && abs(a.style.z-b.style.z)<0.0001)
        }
        let near=row(0,0,0,1.3)
        checkRow(near,left,right)
        precondition(near[mid].style.z-straight[mid].style.z>0.1)
        print("PASS: Parallel and unequal palm tilts, shoulder roll, depth and 3D chord alignment")

        var rig=StackRig(seed,viewport,0)
        rig.steer(DuoPair([hand(left,tilt:-0.86),hand(right,tilt:0.86)])!,nil,0)
        var previous=V.zero,count=0,changes=0
        for n in 0...520 {
            let end=left+V(Float(320+3*n),0)
            let plates=rig.pose(left,end,Double(n+1),90).ice
            checkRow(plates,left,end,false)
            let crown=plates[plates.count/2]
            if count>0 {
                precondition(distance(crown.center,previous)<3,"Adding a pair moved the middle flake")
                if count != plates.count {changes+=1}
            }
            count=plates.count;previous=crown.center
        }
        precondition(changes>=6)
        let diagonal=rig.pose(V(245,330),V(1045,930),602,90)
        checkRow(diagonal.ice,V(245,330),V(1045,930),false)
        print("PASS: Stack without shoulders, diagonal and continuous span across",changes,"pair additions")
    }

    private static func exercise(_ fps:Int) {
        var g=Gesture(mode:.stack),frame=0
        func step(_ input:[Hand],_ seconds:Double=0) {
            for _ in 0..<max(1,Int(seconds*Double(fps))) {
                frame+=1
                // A detector can reverse its two observations between frames.
                g.update(frame.isMultiple(of:2) ? Array(input.reversed()):input,Double(frame)/Double(fps))
            }
        }
        let left=V(480,480),close=left+V(105,0),right=left+V(1100,0)
        step([hand(left-V(30,0),.pinch),hand(left+V(30,0),.pinch)],0.25)
        step([hand(left-V(0,220),.pinch),hand(left+V(0,220),.pinch)],0.4)
        precondition(g.snow.phase == .bloom && abs(g.snow.art.ice[0].radius-220)<1)
        step([hand(left)],0.20)
        precondition(g.snow.phase == .bloom)
        step([hand(left),hand(close)],0.5)

        // Observe new flanking pairs growing, pause, then pull the fan back.
        var growing=false
        for i in 1...fps {
            step([hand(left),hand(mix(close,right,Float(i)/Float(fps)))])
            let row=g.snow.art.ice
            if row.count>3 && row[1].style.x>0 && row[1].style.x<1 {growing=true}
        }
        step([hand(left),hand(right)],0.45)
        precondition(g.snow.phase == .chain && growing)
        let extended=g.snow.art.ice
        checkRow(extended,left,right)
        precondition(extended.count>=9 && extended[3].style.x>0.999)
        step([hand(left),hand(right)],0.30)
        let still=g.snow.art.ice
        precondition(still.count==extended.count)
        for (a,b) in zip(extended,still) {
            precondition(abs(a.style.x-b.style.x)<0.01 && distance(a.center,b.center)<0.5)
        }
        step([hand(left,tilt:-0.84),hand(right)],0.46)
        let fan=g.snow.art.ice
        checkRow(fan,left,right,false)
        let mid=fan.count/2
        precondition(fan[0].style.z-fan[mid].style.z>0.35)
        precondition(abs(fan.last!.style.z-fan[mid].style.z)<0.01)
        step([hand(right)],0.08)
        precondition(g.snow.phase == .chain && abs(g.snow.art.ice[0].style.z-fan[0].style.z)<0.01)
        for dy:Float in [-210,210] {
            let a=left-V(0,dy),b=right+V(0,dy)
            step([hand(a),hand(b)],0.50)
            checkRow(g.snow.art.ice,a,b)
        }
        step([hand(left),hand(right)],0.40)
        step([hand(left,.fist),hand(right)],0.24)
        precondition(g.snow.phase == .chain,"The left fist must not trigger shatter")
        step([hand(left),hand(right)],0.24)
        step([hand(right,.fist)],0.18)
        precondition(g.snow.phase == .chain,"A lone fist cannot confirm shatter")
        step([hand(left),hand(right)],0.40)
        step([hand(left),hand(left+V(550,0))],0.40)
        let partial=g.snow.art.ice.count
        precondition(partial>1 && partial<extended.count)
        step([hand(left),hand(close)],0.45)
        precondition(g.snow.art.ice.count==1)
        step([hand(left),hand(right)],0.45)
        checkRow(g.snow.art.ice,left,right)
        step([hand(left),hand(right,.fist)],0.20)
        precondition(g.snow.phase == .burst && !g.snow.art.ice.isEmpty)
        step([],1.7)
        precondition(g.snow.phase == .pinch && g.snow.art.ice.isEmpty)
        print("PASS: Stack growth, hold, fan tilt, loss, retraction and right fist at",fps,"Hz")
    }

    // The nearest facets must win independently of the order in which
    // translucent plates are submitted, with the finger matte applied last.
    private static func checkRendering() throws {
        let device=MTLCreateSystemDefaultDevice()!
        let renderer=try Renderer(device,URL(fileURLWithPath:"Light.metal"))
        let w=1920,h=1080
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.usage = .renderTarget;desc.storageMode = .shared
        let target=device.makeTexture(descriptor:desc)!
        let camera=buffer(w,h)
        CVPixelBufferLockBaseAddress(camera,[])
        memset(CVPixelBufferGetBaseAddress(camera),56,CVPixelBufferGetBytesPerRow(camera)*h)
        CVPixelBufferUnlockBaseAddress(camera,[])
        let left=V(240,480),right=V(1680,670)
        var rig=StackRig(SnowSprite(left,200,-Float.pi/2),V(1920,1080),0)
        rig.steer(DuoPair([hand(left,tilt:-0.86),hand(right,tilt:0.86)])!,nil,1)
        let row=rig.pose(left,right,1,100)
        checkRow(row.ice,left,right,false)
        let x=row.ice.map{$0.radius}
        precondition(x[x.count/2]>(x[0]+x.last!)*0.52)
        func read(_ art:SnowArt,_ fingers:[FingerSegment]=[]) throws ->[UInt32] {
            let scene=Scene(video:camera,faces:art.thread,fingers:fingers,ice:art.ice)
            let cmd=renderer.render(scene,to:target)!
            cmd.waitUntilCompleted()
            if let error=cmd.error {throw error}
            var pixels=[UInt32](repeating:0,count:w*h)
            target.getBytes(&pixels,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
            return pixels
        }
        let image=try read(row)
        let reversed=try read(SnowArt(ice:Array(row.ice.reversed())))
        precondition(image==reversed,"Stack must resolve depth independently of draw order")
        let finger=FingerSegment(endpoints:SIMD4(240,435,240,525),profile:SIMD4(31,30,1,1))
        let occluded=try read(row,[finger])
        let center=w*480+240
        precondition(image[center]&255>135 && occluded[center]&255==56)
        precondition(image[0]==occluded[0] && image[0]&255==56)
        let burst=try read(row.shatter(0.23))
        precondition(burst != image && burst.contains{$0&255>145})
        print("PASS: 1080p Stack depth, foreshortening, simulated video, finger occlusion and shatter")
    }

    static func main() throws {
        checkOpening()
        try checkRendering()
        precondition(Mode.stack.isPairSnow && Mode.duo.isPairSnow)
        precondition(!Mode.snow.isPairSnow && !Mode.crystal.isPairSnow)
        for fps in [30,60,120] {exercise(fps)}
    }
}
