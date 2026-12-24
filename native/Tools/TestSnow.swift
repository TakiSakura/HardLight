import CoreVideo
import Foundation
import simd
import Metal

private enum Pose {case pinch,open,fist}
private func hand(_ x:Float,_ y:Float,_ pose:Pose,_ size:Float=100)->Hand {
    let c=V(x,y)
    var p=Array(repeating:c,count:21)
    p[0]=c+V(0,0.80)*size
    for i in 0..<4 {
        let k=5+4*i
        let dx=Float(i)/3-0.5
        p[k]=c+V(dx,-0.20)*size
        p[k+1]=c+V(dx,-0.51)*size
        p[k+2]=c+V(dx,-0.74)*size
        p[k+3]=c+V(dx,pose == .fist ? 0.2:-1.10)*size
    }
    if pose == .pinch {p[4]=c+V(-3,0);p[8]=c+V(3,0)}
    if pose == .open {p[4]=c+V(0.8,0.25)*size}
    return Hand(p:p,z:Array(repeating:0,count:21))
}

@main struct TestSnow {
    private static func checkSteadiness(_ fps:Int,_ size:Float) {
        var seq=SnowSequence(),n=0
        func tick(_ input:[Hand]) {
            n+=1
            seq.step(input,input,Double(n)/Double(fps))
        }
        func draw(_ half:Float,_ jitter:Float) {
            let a=V(640,360)+V(jitter,half+jitter)*size
            let b=V(640,360)-V(jitter,half+jitter)*size
            tick([hand(a.x,a.y,.pinch,size),hand(b.x,b.y,.pinch,size)])
        }
        for _ in 0..<fps/4 {draw(0.3,0)}
        draw(1.1,0)
        var worst:Float=0
        for i in 0..<fps {
            draw(1.1,i%2==0 ? 0.02:-0.02)
            let flake=seq.art.ice[0]
            worst=max(worst,abs(flake.radius/size-1.1),abs(cos(flake.pose.w)))
        }
        precondition(worst<0.008)
        // Fast length changes bypass damping even with lateral noise.
        for half:Float in [1.5,0.8,1.6,2] {
            draw(half,0)
            precondition(abs(seq.art.ice[0].radius/size-half)<0.001)
        }
        func palm(_ x:Float) {tick([hand(640+x*size,360,.open,size)])}
        for _ in 0..<fps/4 {palm(0)}
        for _ in 0..<fps/4 {palm(3)}
        for _ in 0..<fps/4 {palm(5)}
        precondition(seq.phase == .chain && seq.art.ice[0].handoff == .zero)
        for i in 0..<fps {
            palm(5+(i%2==0 ? 0.02:-0.02))
            precondition(abs(seq.lastPull/size-5)<0.008)
        }
        // A small deliberate movement must not be lost to a dead zone.
        for _ in 0..<fps/2 {palm(5.02)}
        precondition(abs(seq.lastPull/size-5.02)<0.001)
        for x:Float in [4,5.2,4.1] {
            palm(x)
            precondition(abs(seq.lastPull/size-x)<0.001)
        }
        for _ in 0..<fps/5 {tick([])}
        palm(4.12)
        precondition(abs(seq.lastPull/size-4.12)<0.001)
        print("PASS: steady draw and chain, fast reversal and reacquisition",fps,size,"peak draw error",worst)
    }

    private static func checkDuo(_ fps:Int) {
        var g=Gesture(mode:.duo),n=0
        func tick(_ input:[Hand],_ seconds:Double) {
            for _ in 0..<max(1,Int(seconds*Double(fps))) {
                n+=1
                g.update(n%2==0 ? Array(input.reversed()):input,Double(n)/Double(fps))
            }
        }
        tick([hand(450,400,.pinch),hand(510,400,.pinch)],0.25)
        tick([hand(480,180,.pinch),hand(480,620,.pinch)],0.4)
        precondition(g.snow.phase == .bloom)
        tick([hand(480,400,.open)],0.25)
        precondition(g.snow.phase == .bloom)
        tick([hand(480,400,.open),hand(600,400,.open)],0.5)
        precondition(g.snow.phase == .sweep)
        tick([hand(310,480,.open),hand(1400,300,.open)],0.55)
        let row=g.snow.art.ice
        precondition(g.snow.phase == .chain && row.count>3)
        func tip(_ f:SnowSprite)->V {f.center+f.radius*V(cos(f.pose.w),sin(f.pose.w))}
        precondition(distance(row[0].center,V(310,480))<0.15 && distance(tip(row.last!),V(1400,300))<0.15)
        tick([hand(410,410,.open),hand(1500,230,.open)],0.55)
        for (a,b) in zip(row,g.snow.art.ice) {
            precondition(distance(a.center+V(100,-70),b.center)<0.2 && abs(a.radius-b.radius)<0.2)
        }
        tick([hand(410,410,.fist),hand(1500,230,.open)],0.25)
        precondition(g.snow.phase == .chain)
        tick([hand(410,410,.open),hand(1500,230,.open)],0.25)
        tick([hand(430,410,.open)],0.1)
        precondition(distance(g.snow.art.ice[0].center,V(430,410))<0.2)
        tick([hand(1500,230,.fist)],0.15)
        precondition(g.snow.phase == .chain && distance(g.snow.art.ice[0].center,V(430,410))<0.2)
        tick([hand(430,410,.open),hand(535,410,.open)],0.3)
        precondition(g.snow.art.ice.count==1)
        tick([hand(430,410,.open),hand(1520,410,.open)],0.4)
        tick([hand(430,410,.open),hand(1520,410,.fist)],0.19)
        precondition(g.snow.phase == .burst)
        tick([],1.7)
        precondition(g.snow.phase == .pinch)
        print("PASS: Duo pickup, two-hand translation, temporary loss, retraction and right fist at",fps,"Hz")
    }

    private static func checkDuoTurn(_ fps:Int) {
        let seed=SnowSprite(V(340,340),120,-Float.pi/2)
        var rig=DuoRig(seed,V(1280,720),0,bodyX:640)
        var angle=seed.pose.w
        for i in 0...2*fps {
            let seconds=Double(i)/Double(fps)
            let t=Float(seconds)
            let span=65+915*smooth((t-0.12)/0.87)-965*smooth((t-1.12)/0.68)
            let left=seed.center+V(-122,44)*smooth(t/0.7)
            let right=left+V(span,span*0.28*sin(4*t))
            let art=rig.pose(left,right,seconds,60)
            let first=art.ice[0]
            let rotation=(first.pose.w-angle).remainder(dividingBy:Float.pi/3)
            precondition(abs(rotation)<12/Float(fps),"Pickup or retraction turned too quickly")
            angle=first.pose.w
            if i==0 {precondition(first.radius==seed.radius && first.center==seed.center)}
            if t>=0.32 {precondition(abs(first.radius-rig.arc.radius)<0.01)}
            var tip=first.center+first.radius*V(cos(angle),sin(angle))
            for flake in art.ice.dropFirst() {
                let spoke=flake.radius*V(cos(flake.pose.w),sin(flake.pose.w))
                precondition(distance(tip,flake.center-spoke)<0.01)
                tip=flake.center+spoke
            }
            if i==fps {
                precondition(art.ice.last!.handoff.w==1)
                precondition(distance(art.thread.last?.ab.highHalf ?? tip,right)<1.5)
            }
            if i==2*fps {precondition(art.ice.count==1)}
        }
        print("PASS: Duo handoff, turn continuity and complete growth at",fps,"Hz")
    }

    private static func checkPalmBridge(_ fps:Int) {
        let dt=1/Double(fps),v=Float(600)
        var palms=DuoPalms()
        var t=0.0
        func sample(_ x:Float,_ y:Float?)->V {
            t+=dt
            let left=hand(x,400,.open,60)
            let pair=y.flatMap{DuoPair([left,hand($0,400,.open,60)])}
            let (a,b)=palms.sample(pair,single:pair==nil ? left:nil,time:t,frame:nil)
            precondition(abs(a.x-x)<0.05)
            return b
        }
        var end=V.zero
        for i in 0...fps/5 {
            end=sample(350,650+v*Float(i)*Float(dt))
        }
        let last=end
        end=sample(344,nil)
        precondition(abs(end.x-last.x-v*Float(dt))<0.5)
        for _ in 0..<fps/4 {end=sample(337,nil)}
        precondition(end.x-last.x<65 && end.x-last.x>30)
        // Simulate a long occlusion. A distant re-detection should not
        // teleport the chain, even after the visual bridge has stopped.
        t+=0.13
        let target=end.x+360
        var peak:Float=0
        for _ in 0..<fps/3 {
            let next=sample(337,target)
            precondition(next.x>=end.x-0.01 && next.x<=target+0.01)
            peak=max(peak,next.x-end.x)
            end=next
        }
        precondition(peak<3900*Float(dt) && abs(end.x-target)<0.01)
        print("PASS: Duo independent palm motion and bounded recovery at",fps,"Hz")
    }

    private static func checkWidePull() {
        // A diagonal stretch with the right palm well above the left.
        for width:Float in [1280,1920,3840] {
            let k=width/2404
            let left=V(288,930)*k,delta=V(1670,-710)*k
            let arc=DuoArc(222*k,V(width,width*9/16),origin:left,bodyX:1000*k)
            let ordinary=arc.row(left,delta*0.90),wide=arc.row(left,delta)
            precondition(arc.projectedTips.count==5 && wide.ice.count==7)
            precondition(ordinary.ice.count>=6 && ordinary.ice[4].handoff.w==1)
            precondition(ordinary.ice[5].handoff.w<1)
            precondition(wide.ice.dropFirst().allSatisfy{$0.handoff.w==1})
            precondition(wide.ice[4].radius>wide.ice[5].radius && wide.ice[5].radius>wide.ice[6].radius)
            for i in 0..<5 {
                precondition(abs(ordinary.ice[i].radius-wide.ice[i].radius)<0.01)
            }
            let thread=wide.thread.last!.ab
            precondition(distance(thread.lowHalf,thread.highHalf)<0.035*width)
            precondition(distance(thread.highHalf,left+delta)<0.01)
            let back=arc.row(left,delta*0.78)
            precondition(back.ice.count==5)
        }
        print("PASS: Duo wide pulls add two complete crystals and retract at three resolutions")
    }

    private static func checkRigidArc() {
        let left=V(270,400),arc=DuoArc(170,V(1920,1080))
        var sizes=[Int:Float]()
        for angle:Float in [-0.65,0,0.42,0.92] {
            var previousLength:Float=0
            for d in stride(from:arc.radius+1,to:1600,by:3.5) {
                let delta=V(cos(angle),sin(angle))*d
                let art=arc.row(left,delta)
                let payout=art.ice.dropFirst().reduce(arc.radius){$0+2*$1.radius}
                precondition(payout>=previousLength-0.01,"A steady pull must not retract a flake")
                previousLength=payout
                var tip=left
                for (i,f) in art.ice.enumerated() {
                    let spoke=V(cos(f.pose.w),sin(f.pose.w))*f.radius
                    precondition(f.style.z==1 && f.surface.w==0)
                    if i>0 {precondition(distance(tip,f.center-spoke)<0.01)}
                    if f.style.x==1 {
                        if let r=sizes[i] {precondition(abs(f.radius-r)<0.02)}
                        sizes[i]=f.radius
                    }
                    tip=f.center+spoke
                }
                if let beam=art.thread.last {
                    precondition(distance(tip,beam.ab.lowHalf)<0.01)
                    tip=beam.ab.highHalf
                }
                precondition(distance(tip,left+delta)<0.01)
                precondition(distance(art.shatter(0.01).ice.last!.center,tip)<0.01)
            }
        }
        let full=arc.row(left,V(1650,0))
        precondition(full.ice.count==arc.links+1 && full.ice.dropFirst().allSatisfy{$0.handoff.w==1})
        // The 0.5.21 orbit still sets the projected rest diameters.
        // Live joint angles now respond to gravity and tension.
        let screen=V(1920,1080),span=screen.x*DuoArc.spanFraction
        let anchor=V((screen.x-span)*0.5,320)
        var peaks=[Float]()
        for pivot:Float in [0.36,0.50,0.64] {
            let torso=anchor.x+span*pivot
            let orbit=DuoArc(170,screen,origin:anchor,bodyX:torso)
            let chain=orbit.row(anchor,V(span+80,0)).ice.prefix(orbit.projectedTips.count)
            let largest=chain.map{$0.radius}.max()!
            precondition(largest>1.3*max(chain.first!.radius,chain.last!.radius))
            var nearest=anchor
            var previous=anchor
            for (i,flake) in chain.enumerated() {
                let pt=anchor+orbit.projectedTips[i]
                precondition(abs(distance(previous,pt)-flake.radius*(i==0 ? 1:2))<0.01)
                previous=pt
                let local=(pt.x-anchor.x)/span-pivot
                let side=local<0 ? pivot:1-pivot
                let ratio=abs(local)/side
                // Invert the projected X coordinate independently.
                var lo:Float=0,hi:Float=1
                for _ in 0..<20 {
                    let u=(lo+hi)*0.5
                    if u*1.405/(1+0.405*u*u)<ratio {lo=u} else {hi=u}
                }
                let y=anchor.y+span*0.165*(1-ratio*(lo+hi)*0.5)
                precondition(abs(pt.y-y)<0.01)
                if pt.y>nearest.y {nearest=pt}
            }
            precondition(nearest.y-anchor.y>span*0.15 && abs(nearest.x-torso)<span*0.14)
            peaks.append(nearest.x)
        }
        precondition(peaks[0]<peaks[1] && peaks[1]<peaks[2])
        print("PASS: Duo keeps 0.5.21 projected diameters at three torso positions")
        func sag(_ delta:V)->(drop:Float,low:Float) {
            let chain=arc.row(.zero,delta)
            var lowest=V.zero,drop:Float=0
            var previous:SnowSprite?
            for flake in chain.ice {
                let tip=flake.center+V(cos(flake.pose.w),sin(flake.pose.w))*flake.radius
                if tip.y>lowest.y {lowest=tip}
                drop=max(drop,tip.y-tip.x*delta.y/delta.x)
                if let prev=previous {
                    let load=(prev.radius*(prev.style.w==0 ? 0.5:1)+flake.radius)*arc.load(length(delta))/length(delta)
                    precondition(abs(tan(prev.pose.w)-tan(flake.pose.w)-load)<0.001)
                }
                previous=flake
            }
            return (drop/delta.x,lowest.x/delta.x)
        }
        let loose=sag(V(700,0)),tight=sag(V(span,0))
        let raised=sag(V(990,-310)),lowered=sag(V(990,310))
        precondition(loose.drop>tight.drop+0.035)
        precondition(raised.low<0.46 && lowered.low>0.54)
        print("PASS: gravity and tension. Sag ratios",loose.drop,tight.drop,"low points",raised.low,lowered.low)
        for dy:Float in [-1550,-1250,-950,950,1250,1550] {
            let nearVertical=arc.row(left,V(1,dy))
            let tail=nearVertical.ice.last!
            let end=tail.center+tail.radius*V(cos(tail.pose.w),sin(tail.pose.w))
            if abs(dy)>span*1.3 {
                let beam=nearVertical.thread.last!
                precondition(distance(beam.ab.lowHalf,end)<0.01)
                precondition(distance(beam.ab.highHalf,left+V(1,dy))<0.01)
            } else {
                precondition(nearVertical.thread.isEmpty && distance(end,left+V(1,dy))<0.01)
            }
        }
        print("PASS: Duo constant radii, coincident joints and right-to-left shatter origin")
    }

    static func main() throws {
        checkRigidArc()
        checkWidePull()
        for fps in [30,60,120] {checkDuo(fps);checkPalmBridge(fps);checkDuoTurn(fps)}
        for fps in [30,60,120] {
            for size:Float in [50,100] {checkSteadiness(fps,size)}
        }
        for direction:Float in [-1,1] {
            for fps in [30,60,120] {
                var g=Gesture(mode:.snow),n=0
                func tick(_ input:[Hand],_ seconds:Double) {
                    for _ in 0..<max(1,Int(seconds*Double(fps))) {
                        n+=1
                        g.update(n%2==0 ? Array(input.reversed()):input,Double(n)/Double(fps))
                    }
                }
                let near=[hand(670,360,.pinch),hand(610,360,.pinch)]
                let far=[hand(640,160,.pinch),hand(640,560,.pinch)]
                tick(near,0.27)
                precondition(g.snow.phase == .draw && g.snow.art.thread.count==1)
                let mid=[hand(640,243.75,.pinch),hand(640,476.25,.pinch)]
                tick(mid,0.42)
                let partial=g.snow.art.ice[0]
                precondition(g.snow.phase == .draw && abs(partial.style.x-0.5)<0.005)
                tick(mid,1.8)
                precondition(abs(g.snow.art.ice[0].style.x-partial.style.x)<0.005)
                tick([],0.1)
                precondition(abs(g.snow.art.ice[0].style.x-partial.style.x)<0.005)
                tick(far,0.5)
                precondition(g.snow.phase == .bloom)
                tick(far,1.2)
                tick(mid,0.5)
                precondition(g.snow.phase == .draw && abs(g.snow.art.ice[0].style.x-0.5)<0.005)
                tick(near,0.5)
                precondition(g.snow.art.ice.isEmpty && g.snow.art.thread.count==1)
                tick(far,0.5)
                precondition(g.snow.phase == .bloom && g.snow.art.ice.count==1)
                precondition(g.snow.art.ice[0].style.x==1 && g.shapes.isEmpty)
                let fixed=g.snow.art.ice[0].pose
                tick([],0.15)
                precondition(g.snow.phase == .bloom)
                tick([hand(640,390,.open),hand(920,120,.pinch)],0.28)
                precondition(g.snow.phase == .sweep)
                // Pick up off-center, then cross the palm to the opposite
                // side without leaving the original flake's quiet region.
                for dx:Float in [-120,0,120,176] {
                    tick([hand(640+dx*direction,350,.open)],0.27)
                    precondition(g.snow.phase == .sweep && g.snow.art.thread.isEmpty)
                    precondition(g.snow.art.ice.count==1 && g.snow.art.ice[0].pose==fixed)
                }
                tick([hand(640+direction*260,360,.open)],0.28)
                precondition(g.snow.phase == .chain && g.snow.art.ice.count==2)
                let turning=g.snow.art.ice[0]
                precondition(turning.handoff.z>0 && turning.handoff.z<1 && turning.pose==fixed)
                tick([],0.08)
                precondition(g.snow.art.ice[0].handoff==turning.handoff)
                tick([hand(640+direction*260,360,.open)],1.5)
                let paused=g.snow.art.ice[0]
                precondition(abs(paused.handoff.z-turning.handoff.z)<0.002)
                precondition(paused.handoff.z>0.75 && paused.handoff.z<0.95)
                tick([hand(640+direction*220,360,.open)],0.3)
                precondition(g.snow.art.ice[0].handoff.z>paused.handoff.z)
                tick([hand(640+direction*355,360,.open)],0.24)
                precondition(g.snow.art.ice[0].handoff.z>0 && g.snow.art.ice[0].handoff.z<paused.handoff.z)
                tick([hand(640+direction*460,360,.open)],0.24)
                precondition(g.snow.art.ice[0].handoff == .zero)
                tick([hand(640+direction*340,360,.open)],0.20)
                tick([hand(640+direction*202,360,.open)],0.2)
                precondition(g.snow.art.ice[0].handoff == .zero)
                let opening=g.snow.art.ice[1].style.x
                let locked=g.snow.art.ice[0]
                precondition(opening>0 && opening<1)
                tick([hand(640+direction*160,360,.open)],0.24)
                precondition(g.snow.phase == .chain)
                tick([hand(640+direction*124,360,.open)],0.24)
                precondition(g.snow.phase == .chain && g.snow.art.ice[1].style.x<opening)
                tick([hand(640,360,.open)],0.26)
                precondition(g.snow.phase == .chain && g.snow.art.ice.count==1)
                tick([hand(640-direction*80,360,.open)],0.26)
                let opposite=g.snow.art.ice[0].surface
                precondition(g.snow.phase == .chain && opposite==locked.surface && g.snow.art.ice.count==1)
                precondition(g.snow.art.ice[0].orbit==locked.orbit)
                let strikeDistance:Float=fps==30 ? 450:510
                for i in 1...fps {
                    tick([hand(640+direction*strikeDistance*Float(i)/Float(fps),360,.open)],0)
                    precondition(g.snow.art.ice.first?.pose==fixed)
                }
                let end=640+direction*strikeDistance
                tick([hand(end,360,.open)],0.22)
                let row=g.snow.art.ice
                precondition(g.snow.phase == .chain && row.count==3)
                precondition(row.allSatisfy{$0.radius==fixed.z && $0.surface.w>0})
                precondition(row[0].center==fixed.lowHalf && row[1].screenRadius>row[0].screenRadius && row[1].center.y>row[0].center.y)
                precondition(row[1].style.x==1 && row[2].style.x>0 && row[2].style.x<1)
                tick([hand(end,360,.open)],0.64)
                precondition(abs(g.snow.art.ice[2].style.x-row[2].style.x)<0.005)
                for y:Float in [245,380,480,360] {
                    tick([hand(end,y,.open)],0.24)
                    let moved=g.snow.art.ice
                    precondition(moved.map{$0.pose}==row.map{$0.pose})
                    precondition(moved.map{$0.orbit}==row.map{$0.orbit})
                    precondition(moved.map{$0.surface}==row.map{$0.surface})
                    precondition(abs(moved[2].style.x-row[2].style.x)<0.005)
                }
                var rolled=hand(end,360,.open)
                rolled.p[0].y+=92
                tick([rolled],0.24)
                precondition(g.snow.phase == .chain)
                tick([hand(end,360,.open)],0.2)
                tick([],0.11)
                tick([hand(end,360,.fist)],0.034)
                tick([hand(end,360,.open)],0.23)
                precondition(g.snow.phase == .chain)
                let strike=hand(end,360,.fist)
                let open=hand(end,360,.open)
                // A forward push, one extended finger, a loose thumb and
                // a shallow curl all used to pass the old shatter gate.
                tick([hand(end,360,.open,145)],0.36)
                precondition(g.snow.phase == .chain)
                tick([open],0.24)
                for i in [8,12,16,20] {
                    var partial=strike
                    partial.p[i]=open.p[i]
                    tick([partial],0.26)
                    precondition(g.snow.phase == .chain)
                }
                var loose=strike
                loose.p[4]=V(end+36,360)
                tick([loose],0.25)
                precondition(g.snow.phase == .chain)
                var shallow=strike
                for i in [8,12,16,20] {shallow.p[i].y=shallow.p[i-2].y+4}
                tick([shallow],0.26)
                precondition(g.snow.phase == .chain)
                tick([open],0.22)
                // Replay a side grip with a thumb crossing the knuckle.
                // A folded index may disappear behind the thumb, but a
                // pointing finger must still prevent a shatter.
                func sideGrip(_ pose:Hand,_ shouldBreak:Bool) {
                    var seq=g.snow
                    let start=Double(n)/Double(fps)
                    for k in 1...Int(ceil(Double(fps)*0.105)) {
                        seq.step([pose],[pose],start+Double(k)/Double(fps))
                    }
                    precondition(seq.phase == (shouldBreak ? .burst:.chain))
                }
                var side=hand(end,360,.fist,70)
                side.p[4]=V(end-60,317)
                sideGrip(side,true)
                side.p[8]=V(end-35,312)
                sideGrip(side,true)
                side.p[8]=V(end-35,283)
                sideGrip(side,false)
                side.p[8]=V(end-35,312)
                side.p[12]=open.p[12]
                sideGrip(side,false)
                // A lost frame breaks the confirmation window.
                tick([strike],0.05)
                precondition(g.snow.phase == .chain)
                tick([],0.035)
                tick([strike],0.05)
                precondition(g.snow.phase == .chain)
                tick([strike],0.09)
                precondition(g.snow.phase == .burst)
                // Wait for the staggered burst to reach the first flake.
                tick([],0.08)
                // A sliver of the newest flake produces fewer fragments.
                let expected=92+Int(46*row[2].style.x)
                precondition(g.snow.phase == .burst && g.snow.art.ice.count>=expected)
                tick([],1.70)
                precondition(g.snow.phase == .pinch && g.snow.art.ice.isEmpty)
                tick(near,0.22)
                precondition(g.snow.phase == .draw)
            }
        }
        for scale:Float in [0.5,1,1.5] {
            for axis in [V(1,0),V(0,1),V(0.6,0.8)] {
                var seq=SnowSequence()
                func input(_ span:Float,_ time:Double) {
                    let a=V(640,360)-axis*span*scale/2,b=V(640,360)+axis*span*scale/2
                    let pair=[hand(a.x,a.y,.pinch,100*scale),hand(b.x,b.y,.pinch,100*scale)]
                    seq.step(pair,pair,time)
                }
                input(55,0);input(55,0.1);input(232.5,0.11)
                precondition(abs(seq.art.ice[0].style.x-0.5)<0.0001)
                input(360,0.115)
                precondition(seq.phase == .draw && seq.art.ice[0].style.x<0.89)
                input(400,0.12)
                precondition(seq.phase == .bloom && seq.art.ice[0].style.x==1)
                let open=[hand(640,360,.open,100*scale)]
                seq.step(open,open,0.125)
                precondition(seq.phase == .bloom)
                input(232.5,0.13)
                precondition(abs(seq.art.ice[0].style.x-0.5)<0.0001)
            }
        }
        print("PASS: distance-driven pause, immediate fast draw, reversal, scale and orientation")
        print("PASS: 30/60/120 Hz, both directions, hand order, dropout, open push and partial grip rejection, side and frontal fists, restart")
        do {
            var seq=SnowSequence()
            func feed(_ pair:[Hand],_ t:Double) {seq.step(pair,pair,t)}
            func pair(_ x:Float,_ gap:Float=6)->[Hand] {
                var h=hand(x,360,.pinch)
                h.p[4].x=x-gap/2;h.p[8].x=x+gap/2
                return [hand(400,360,.pinch),h]
            }
            feed(pair(460),0);feed(pair(460),0.1)
            feed(pair(500),0.12)
            precondition(seq.art.thread.count==1 && seq.art.ice[0].style.y>0 && seq.art.ice[0].style.y<1)
            feed(pair(730),0.16)
            feed(pair(760,88),0.18)
            precondition(seq.art.ice[0].radius==180)
            feed(pair(810,86),0.21)
            precondition(seq.phase == .draw && seq.art.ice[0].radius==205)
            feed(pair(820,86),0.25)
            precondition(seq.art.ice[0].radius==205)
            feed(pair(650),0.27)
            feed([hand(390,360,.pinch)],0.29)
            precondition(seq.art.ice[0].radius==130)
            feed([hand(525,360,.pinch)],0.30)
            feed([],0.31)
            feed([hand(360,360,.pinch)],0.37)
            precondition(seq.art.ice[0].radius==130)
            feed(pair(630),0.39)
            precondition(seq.art.ice[0].radius==115)
            for n in 0...18 {feed(pair(650,145),0.4+Double(n)/60)}
            precondition(seq.phase == .pinch && seq.art.ice.isEmpty)
            print("PASS: Draw thread blend, weak pinch, missed hand, expiry, reversal and release")
        }
        let seed=SnowSprite(V(500,360),180,-Float.pi/2)
        for sign:Float in [-1,1] {
            let start=SnowSprite(V(sign>0 ? 500:2600,360),180,-Float.pi/2)
            let trail=SnowTrail(start,entry:V(190*sign,12),viewport:V(3100,1080))
            let surface=trail.surface
            for angle:Float in [-3.08,-1.57,-0.79,0,0.56,1.57,2.94] {
                let seed=SnowSprite(start.center,start.radius,angle)
                var turn=SnowTrail(seed,entry:V(190*sign,12),viewport:V(3100,1080))
                var previous:Float=1
                for step in 0...40 {
                    let span=SnowTrail.start+(SnowTrail.finish-SnowTrail.start)*Float(step)/40
                    let row=turn.pull(sign*seed.radius*span).ice
                    let a=row[0],weight=a.handoff.z
                    precondition(a.pose==seed.pose && weight<=previous && previous-weight<0.05)
                    previous=weight
                    if step==0 {
                        precondition(row.count==1 && weight==1 && abs(a.screenRadius-seed.radius)<0.001)
                        let diff=atan2(a.handoff.y,a.handoff.x)-sign*angle
                        precondition(abs(diff.remainder(dividingBy:Float.pi/3))<0.0001)
                    } else if row.count>1 {
                        let flat=seed.center+V(sign*a.handoff.x,a.handoff.y)*seed.radius
                        let projected=surface.column(1)
                        let rotation=a.handoff.w
                        let axis=V(cos(rotation),sin(rotation))
                        let basis=(projected.x*axis+projected.y*V(-axis.y,axis.x))
                        let scale=a.screenRadius/surface.column(0).z
                        let curved=seed.center+V(sign,1)*basis*scale
                        let shared=mix(curved,flat,weight)
                        let next=row[1].center+(surface.screen(1)-surface.screen(2))
                        precondition(distance(shared,next)<0.001)
                    }
                }
                precondition(previous==0 && turn.locked && turn.pull(0).ice[0].handoff == .zero)
            }
            // A short available span must still allow a full lock before
            // the end. A reversal can never restore the flat seed afterward.
            let edge=SnowSprite(V(sign>0 ? 1100:180,360),180,0.2)
            var short=SnowTrail(edge,entry:V(180*sign,0),viewport:V(1280,720))
            precondition(short.turnEnd<SnowTrail.finish && short.turnEnd>SnowTrail.start)
            _=short.pull(sign*short.surface.orbit.z*edge.radius)
            precondition(short.locked && short.pull(0).ice.first?.handoff == .zero)
            let spans:[Float]=[0.1,0.5,1.5,2,2.5,4,6,8,10,14,16]
            let pulls=spans.map{surface.screen($0).x-start.center.x}
            let rows=pulls.map{trail.frame($0).ice}
            for (span,pull) in zip(spans,pulls) {
                let row=trail.frame(pull).ice
                let visible=surface.reveal(pull)
                precondition(abs(visible-span)<0.0001 && row[0].pose==start.pose)
                precondition(abs(surface.screen(visible).x-start.center.x-pull)<0.02)
                for (a,b) in zip(row,trail.flakes) {
                    precondition(a.pose==b.pose && a.surface==b.surface && a.orbit==b.orbit)
                    precondition(a.screenRadius==b.screenRadius)
                }
                if let head=row.last,head.style.x<1 {
                    let flash=trail.frame(pull).shatter(0.02).ice.last!
                    precondition(abs(flash.center.x-start.center.x-pull)<0.02)
                }
                precondition(row.count==1+Int((span+1)/2))
                precondition(row.allSatisfy{$0.radius==seed.radius})
                for (a,b) in zip(row,row.dropFirst()) {
                    precondition(b.surface.z-a.surface.z==2)
                    precondition((b.center.x-a.center.x)*sign>0)
                    precondition(distance(surface.screen(a.surface.z+1),surface.screen(b.surface.z-1))<0.001)
                    precondition(abs(b.style.x-clip((span-b.surface.z+1)/2))<0.0001)
                }
            }
            // Crossing a joint starts the next link while the previous
            // link still has unfinished facets. No clock advances either.
            func at(_ s:Float)->[SnowSprite] {
                trail.frame(surface.screen(s).x-start.center.x).ice
            }
            // The axial leaves keep their Draw timing while the first short arms emerge.
            for index in 1..<trail.flakes.count {
                for fraction:Float in [0.10,0.22,0.45,0.70,0.82,0.95,0.999,1] {
                    let s=Float(2*index-1)+2*fraction
                    let link=at(s)[index]
                    let seed=SnowArt.draw(.zero,V(400*fraction,0),100)
                    precondition(abs(link.handoff.y-(seed.ice.first?.style.x ?? 0))<0.0001)
                    precondition(abs(link.handoff.x-(seed.ice.first?.style.y ?? 0))<0.0001)
                    if fraction<=0.82 {precondition(link.handoff.w<0.00001)}
                    else {precondition(link.handoff.w>0 && link.handoff.w<0.15)}
                }
            }
            let end=surface.screen(surface.length).x-start.center.x
            func terminal(_ fraction:Float)->SnowSprite {
                trail.frame(end+sign*surface.radius*SnowTrail.endPull*fraction).ice.last!
            }
            let half=terminal(0.5)
            precondition(half.style.x==1 && half.handoff.y==1 && (0.4...0.6).contains(half.handoff.w))
            precondition(terminal(1).handoff.w>0.999 && terminal(1).pose==half.pose)
            precondition(terminal(0.5).handoff==half.handoff && terminal(0).handoff.w>0)
            for index in 1...7 {
                let joint=Float(2*index+1)
                let onset=at(joint+0.2),later=at(joint+0.8)
                precondition(onset[index].style.x==1 && onset[index+1].style.x>0)
                precondition(onset[index].handoff.w<later[index].handoff.w && later[index].handoff.w<1)
                var previous:Float=0
                for fraction:Float in [0,0.2,0.5,0.6,0.8,0.99,0.999,1] {
                    let row=at(joint+2*fraction)
                    let side=row[index].handoff.w
                    precondition(side>previous)
                    let nextFull=fraction>0 && row[index+1].style.x==1
                    precondition((side==1)==nextFull && nextFull==(fraction==1))
                    if fraction==0.6 {precondition(side<0.7)}
                    previous=side
                }
                precondition(at(joint+0.2).map{$0.handoff}==onset.map{$0.handoff})
            }
            let full=trail.frame(3000*sign).ice
            precondition(full.count==9 && full.allSatisfy{$0.style.x==1})
            precondition(full.dropFirst().allSatisfy{$0.handoff.w==1})
            for (pull,original) in zip(pulls,rows).reversed() {
                let back=trail.frame(pull).ice
                precondition(back.map{$0.pose}==original.map{$0.pose})
                precondition(back.map{$0.style}==original.map{$0.style})
                precondition(back.map{$0.handoff}==original.map{$0.handoff})
                precondition(back.map{$0.orbit}==original.map{$0.orbit})
                precondition(back.map{$0.surface}==original.map{$0.surface})
            }
            precondition(trail.frame(0).ice.map{$0.pose}==[start.pose])
        }
        for sign:Float in [-1,1] {
            let seed=SnowSprite(V(sign>0 ? 400:1057.6,360),180,-Float.pi/2)
            let pivot=seed.center.x+sign*382
            let trail=SnowTrail(seed,entry:V(200*sign,11),bodyX:pivot,viewport:V(1457.6,1080))
            let row=trail.frame(1000*sign).ice
            let arc=SnowSurface(row[0])
            let front=arc.orbit.x*arc.length
            precondition(abs(arc.screen(front).x-pivot)<0.01)
            precondition(arc.screen(front).y>seed.center.y+155)
            precondition(distance(arc.screen(arc.length),seed.center+V(1000*sign,55))<0.01)
            precondition(arc.column(front).z>1.22*max(arc.column(0).z,arc.column(arc.length).z))
            for i in 0..<200 {
                let a=arc.screen(Float(i)*arc.length/200)
                let b=arc.screen(Float(i+1)*arc.length/200)
                precondition((b.x-a.x)*sign>0)
            }
        }
        print("PASS: smooth seed handoff, coincident tips, tracking gap and permanent lock")
        print("PASS: torso-centered arc, equal radii, entry-only gate, reversible travel and palm contact")
        // A remote single-frame detection must not steal control, while a
        // consistent returning palm must be accepted after a long sweep.
        var owner=SnowPalm()
        let startHand=hand(400,350,.open),idle=hand(1050,500,.open)
        owner.catchHand(startHand,0)
        func follow(_ hands:[Hand],_ t:Double,_ gap:Double)->Hand? {
            owner.follow(hands,t,gap:gap,unit:100,frame:nil,locked:true)
        }
        precondition(follow([idle,startHand],0.02,0.02)?.palm==startHand.palm)
        precondition(follow([idle],0.1,0.08)==nil && follow([idle],0.15,0.13)==nil)
        precondition(follow([hand(880,350,.open)],0.20,0.18)==nil)
        precondition(follow([hand(900,350,.open)],0.23,0.21)?.palm.x==900)
        let testFrame=buffer(640,480)
        func drawPalm(_ center:Int?) {
            CVPixelBufferLockBaseAddress(testFrame,[])
            defer {CVPixelBufferUnlockBaseAddress(testFrame,[])}
            let stride=CVPixelBufferGetBytesPerRow(testFrame)
            let ptr=CVPixelBufferGetBaseAddress(testFrame)!
            memset(ptr,0,stride*480)
            if let center {
                for y in 150...210 {
                    memset(ptr.advanced(by:y*stride+(639-center-30)*4),180,61*4)
                }
            }
        }
        // Track an edge through a one-hand dropout without inventing
        // motion when the image becomes blank.
        drawPalm(300)
        let contacts=DrawContacts([hand(120,180,.pinch),hand(330,180,.pinch)],0,testFrame,nil)
        drawPalm(306)
        let moved=contacts.bridge([hand(110,180,.pinch)],0.02,testFrame)!
        // The patch samples this feature every four pixels.
        precondition(moved.0.x==110 && abs(moved.1.x-336)<=3)
        drawPalm(nil)
        let blank=contacts.bridge([hand(110,180,.pinch)],0.03,testFrame)!
        precondition(blank.1.x==330)
        var motion=SnowPalm()
        let palm=hand(300,180,.open,80)
        motion.catchHand(palm,0)
        drawPalm(300)
        _=motion.follow([palm],0.02,gap:0.02,unit:80,frame:testFrame,locked:true)
        drawPalm(340)
        _=motion.follow([],0.05,gap:0.03,unit:80,frame:testFrame,locked:true)
        precondition(motion.bridging && abs(motion.position.x-340)<5)
        drawPalm(nil)
        _=motion.follow([],0.07,gap:0.05,unit:80,frame:testFrame,locked:true)
        precondition(!motion.bridging)
        drawPalm(360)
        _=motion.follow([],0.5,gap:0.48,unit:80,frame:testFrame,locked:true)
        precondition(!motion.bridging)
        print("PASS: palm ownership, reacquisition, motion fallback, blank and expired frames")
        let device=MTLCreateSystemDefaultDevice()!
        let renderer=try Renderer(device,URL(fileURLWithPath:"Light.metal"))
        let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:1920,height:1080,mipmapped:false)
        td.usage = .renderTarget;td.storageMode = .shared
        let target=device.makeTexture(descriptor:td)!
        let input=buffer(1920,1080)
        CVPixelBufferLockBaseAddress(input,[])
        memset(CVPixelBufferGetBaseAddress(input),0,CVPixelBufferGetBytesPerRow(input)*1080)
        CVPixelBufferUnlockBaseAddress(input,[])
        for sign:Float in [-1,1] {
            let trail=SnowTrail(SnowSprite(V(sign<0 ? 1700:220,540),107,-Float.pi/2),entry:V(sign*115,7),bodyX:960,viewport:V(1920,1080))
            // Compare the last flat frame with the first curved mesh, and
            // follow the tip through the turn in both sweep directions.
            func readback(_ art:SnowArt)->[UInt32] {
                let cmd=renderer.render(Scene(video:input,faces:[],ice:art.ice),to:target)!
                cmd.waitUntilCompleted()
                var pixels=[UInt32](repeating:0,count:1920*1080)
                target.getBytes(&pixels,bytesPerRow:1920*4,from:MTLRegionMake2D(0,0,1920,1080),mipmapLevel:0)
                return pixels
            }
            if sign<0 {
                // Compare every completed link in a tilted Duo chain to
                // the flat, symmetric Draw crystal at its own scale and roll.
                let duo=DuoArc(155,V(1920,1080)).row(V(140,350),V(1610,265))
                precondition(duo.ice.count>=4 && duo.ice.last!.handoff.w==1)
                for flake in duo.ice.dropFirst() {
                    let reference=SnowArt.bloom(flake.center,flake.radius,flake.pose.w,1)
                    precondition(readback(SnowArt(ice:[flake]))==readback(reference))
                }
                print("PASS: every completed Duo link matches the symmetric Draw crystal pixel for pixel")
                // Sample the inner and outer facets away from the bright
                // spine at a fixed radius to isolate the growth shader.
                func light(_ progress:Float)->(inner:Int,outer:Int) {
                    let pix=readback(.bloom(V(960,540),240,0,progress))
                    func sum(_ xs:Range<Int>,_ ys:Range<Int>)->Int {
                        var value=0
                        for y in ys {for x in xs {
                            value+=Int(pix[(540+y)*1920+960+x] & 255)
                        }}
                        return value
                    }
                    return (sum(54..<86,6..<35),sum(132..<191,8..<60))
                }
                let bare=light(0.05),bud=light(0.14),early=light(0.34)
                let mid=light(0.48),late=light(0.76),end=light(1)
                precondition(bud.outer==bare.outer && bud.inner>bare.inner)
                precondition(bud.inner<early.inner && early.inner<mid.inner && mid.inner<end.inner)
                precondition(bare.outer<early.outer && early.outer<mid.outer && mid.outer<late.outer && late.outer<end.outer)
                precondition(Float(mid.inner)/Float(end.inner)>Float(mid.outer)/Float(end.outer))
                // At this distance, the main facets have opened but all
                // four diagonal spines are still bare. Sample off-axis.
                let sprout=readback(.bloom(V(960,540),240,0,0.32))
                for sx in [-1,1] {
                    for sy in [-1,1] {
                        let center=V(960,540)
                        let axis=V(Float(sx)*0.5,Float(sy)*0.8660254)
                        let side=center+axis*50+V(-axis.y,axis.x)*10
                        let main=center+V(Float(sx)*70,Float(sy)*10)
                        func blue(_ v:V)->UInt32 {sprout[Int(v.y)*1920+Int(v.x)] & 255}
                        precondition(blue(main)>100 && blue(side)<40 && blue(center+axis*50)>125)
                    }
                }
                print("PASS: the pinch-axis leaves open while all four side spines extend")
                // Probe each spoke in the seed's local frame. Their order
                // must follow a rotating draw, then disappear at Bloom.
                for angle:Float in [-Float.pi/2,0.37] {
                    func lengths(_ progress:Float)->[Int] {
                        let pix=readback(.bloom(V(960,540),240,angle,progress))
                        return [-1,2,1,-2,0,3].map { index in
                            let a=angle+Float(index)*Float.pi/3
                            let axis=V(cos(a),sin(a))
                            for radius in stride(from:255,through:1,by:-1) {
                                let xy=V(960,540)+axis*Float(radius)
                                if pix[Int(xy.y)*1920+Int(xy.x)] & 255 > 125 {return radius}
                            }
                            return 0
                        }
                    }
                    let mid=lengths(0.5),full=lengths(1)
                    precondition(mid[0]>mid[1] && mid[1]>mid[2] && mid[2]>mid[3])
                    // At full size the end glint adds a few lit pixels
                    // beyond each pinch. Check against the geometric radius.
                    precondition(mid[4...5].allSatisfy{(240...247).contains($0)})
                    precondition(full.allSatisfy{(240...247).contains($0)} && full.max()!-full.min()!<=2)
                    precondition(lengths(0.5)==mid)
                    print("PASS: staggered draw, fixed pinches, symmetric finish and reversal",mid,full)
                }
            }
            let arc=trail.surface
            // The incoming joint stays fixed as a new flake expands
            // between it and the palm. Check the entire curved filament.
            for s:Float in [1.35,1.92,2.55,5.58,8.42,15.86,16.75] {
                let active=trail.frame(arc.screen(s).x-arc.base.x)
                let pix=readback(active)
                let joint=active.ice.last!.surface.z-1
                for i in 0...80 {
                    let p=arc.screen(joint+(s-joint)*Float(i)/80)
                    let x=Int(p.x),y=Int(p.y)
                    let peak=(-1...1).map{pix[(y+$0)*1920+x] & 255}.max()!
                    precondition(peak>80,"A growing link lost its spine at \(s), sample \(i)")
                }
            }
            if sign>0 {
                // Flatten a real link to isolate the axial and diagonal pixels.
                for travel:Float in [0.56,0.79,0.98,1,1.45,1.61,2] {
                    var link=trail.frame(arc.screen(1+2*travel).x-arc.base.x).ice[1]
                    link.pose=SIMD4(960,540,240,0)
                    link.style.z=1
                    link.surface=SIMD4(1,0,2,4)
                    link.orbit=SIMD4(0.5,0,4,0)
                    let pix=readback(SnowArt(ice:[link]))
                    let radius=link.style.x*240
                    let center=V(720+radius,540)
                    func blue(_ x:Float,_ y:Float)->UInt32 {
                        let p=center+V(x,y)*radius
                        return pix[Int(p.y)*1920+Int(p.x)] & 255
                    }
                    if travel==0.98 {
                        precondition(blue(0.08,-0.13856)>125,"Missing early sprout")
                    }
                    for sx:Float in [-1,1] {for sy:Float in [-1,1] {
                        precondition(blue(0.29*sx,0.04*sy)>85,"Missing axial diamond")
                        if travel>=0.79 {precondition(blue(0.65*sx,0.10*sy)>100)}
                        let arm=blue(0.20*sx,0.34641*sy)
                        if travel<=1 {precondition(arm<20,"Premature side arm")}
                        else {precondition(arm>125,"Missing side arm")}
                    }}
                    if travel>1.6 {
                        var seed=SnowSprite(V(960,540),240,0,1)
                        seed.surface=link.surface
                        seed.orbit=link.orbit
                        let finished=readback(SnowArt(ice:[seed]))
                        precondition((pix==finished)==(travel==2))
                    }
                }
                print("PASS: short early sprouts, overlapping arms, full crystal at the next tip")
            }
            let flat=readback(.bloom(arc.base,arc.radius,-Float.pi/2,1))
            let start=readback(trail.frame(340*sign,progress:0))
            let diff=zip(flat,start).reduce(0){$0+abs(Int($1.0 & 255)-Int($1.1 & 255))}
            precondition(diff<10000,"Discontinuous entry: \(diff)")
            for i in 1...8 {
                let art=trail.frame(340*sign,progress:Float(i)/8)
                let pixels=readback(art)
                let tip=arc.screen(1)+(art.ice[1].center-arc.screen(2))
                precondition((pixels[Int(tip.y)*1920+Int(tip.x)] & 255)>100,"Disconnected handoff")
            }
            let row=trail.frame(1160*sign)
            precondition(row.ice.count==9)
            let command=renderer.render(Scene(video:input,faces:row.thread,ice:row.ice),to:target)!
            command.waitUntilCompleted()
            precondition(command.status == .completed)
            let surface=SnowSurface(row.ice[0])
            var pixels=[UInt32](repeating:0,count:1920*1080)
            target.getBytes(&pixels,bytesPerRow:1920*4,from:MTLRegionMake2D(0,0,1920,1080),mipmapLevel:0)
            // Sample at the same arc coordinate on both sides. The first
            // three links have finished, the fourth is still opening.
            let partial=trail.frame(arc.screen(9.4).x-arc.base.x)
            precondition(partial.ice[3].handoff.w==1 && partial.ice[4].handoff.w<1)
            precondition(partial.ice[5].style.x>0)
            let cmd=renderer.render(Scene(video:input,faces:[],ice:partial.ice),to:target)!
            cmd.waitUntilCompleted()
            var earlier=pixels
            target.getBytes(&earlier,bytesPerRow:1920*4,from:MTLRegionMake2D(0,0,1920,1080),mipmapLevel:0)
            let fixedEnd=Int(abs(arc.screen(6.8).x-arc.base.x))
            for x in 0..<fixedEnd {
                let column=Int(surface.base.x+sign*Float(x))
                for y in 300..<950 {
                    let offset=y*1920+column
                    precondition(earlier[offset]==pixels[offset],"A completed flake moved")
                }
            }
            // Verify that the shader actually grows those side branches.
            let center=partial.ice[4].center
            var changed=0
            for x in Int(center.x)-55...Int(center.x)+55 {
                for y in Int(center.y)-110...Int(center.y)+110 where abs(Float(y)-center.y)>28 {
                    let i=y*1920+x
                    if abs(Int(earlier[i] & 255)-Int(pixels[i] & 255))>45 {changed+=1}
                }
            }
            precondition(changed>150,"Expected unfinished facets behind the moving tip")
            for i in 0..<2290 {
                let p=surface.screen(surface.length*Float(i)/2300)
                precondition((pixels[Int(p.y)*1920+Int(p.x)] & 255)>110,"Gap in projected spine at sample \(i)")
            }
        }
        print("PASS: Metal pixel checks for overlapping growth, fixed geometry and all shared tips, left and right")
        let complete=SnowArt.preview(5.52).ice
        precondition(complete.count>1 && complete.dropFirst().allSatisfy{$0.style.x==1 && $0.handoff.w==1})
        var samples=[Double]()
        for i in 0..<432 {
            autoreleasepool {
                var scene=Scene.preview(Double(i)/60,.snow)
                scene.video=input
                scene.fingers=[FingerSegment(endpoints:SIMD4(600,380,650,365),profile:SIMD4(20,14,0.2,0.1))]
                let command=renderer.render(scene,to:target)!
                command.waitUntilCompleted()
                precondition(command.status == .completed)
                samples.append((command.gpuEndTime-command.gpuStartTime)*1000)
                if [92,181,326,348].contains(i) {
                    var pixels=[UInt32](repeating:0,count:1920*1080)
                    target.getBytes(&pixels,bytesPerRow:1920*4,from:MTLRegionMake2D(0,0,1920,1080),mipmapLevel:0)
                    precondition(pixels.filter{($0 & 255)>128}.count>1000)
                }
            }
        }
        samples.sort()
        print("PASS: 1080p Metal offscreen, simulated camera and finger. GPU ms, median / p95:",samples[216],samples[410])
    }
}
