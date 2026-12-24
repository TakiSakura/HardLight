import CoreVideo
import Foundation
import simd

// Turn both wrists in opposite directions, hold both backs toward the
// lens, then return. The intermediate orientations must not wind up.
private func testCardTurns() {
    let up=XYZ(0,-1,0)
    func palm(_ sign:Float,_ angle:Float)->PalmContact {
        PalmContact(point:XYZ(sign*0.3,0,0.8),normal:XYZ(sign*sin(angle),0,-cos(angle)),up:up,radius:0.04)
    }
    for fps in [30,60,120] {
        var history=BlendHistory(),turns=CardTurns()
        var prior=[Int:XYZ]()
        for tick in 0...fps*2 {
            let t=Double(tick)/Double(fps)
            let phase=clip(Float(min(t,2-t)-0.15)/0.45)
            let angle=Float.pi*phase
            let a=palm(-1,angle),b=palm(1,angle)
            let blend=history.make(a,b,t,cards:true)
            turns.begin(t,13)
            for layer in 0..<13 {
                let u:Float=layer<2 ? Float(layer):Float(layer-1)/12
                let target=blend.pose(u,XYZ(0,0,0.8),0.05)
                let contact=turns.orient(target,layer,CardPlanes(a,b),u)
                if layer<2 {precondition(contact.normal==(layer==0 ? a.normal:b.normal))}
                if let last=prior[layer] {
                    precondition(dot(contact.normal,last)>=cos(24/Float(fps))-0.0001)
                }
                prior[layer]=contact.normal
                if phase==1 {precondition(contact.normal.z>0.999)}
                if phase==0 {precondition(contact.normal.z < -0.999)}
                precondition(dot(contact.up,up)>0.999)
            }
        }
        // Alternating measurements either side of 180° cannot change
        // the chosen route every frame while one hand stays reversed.
        var midpoint:XYZ?
        for i in 0..<fps {
            let twist=Float.pi+(i%2==0 ? Float(0.035):Float(-0.035))
            let transition=history.make(palm(-1,0),palm(1,twist),3+Double(i)/Double(fps),cards:true)
            let n=transition.pose(0.5,XYZ(0,0,0.8),0.05).normal
            if let midpoint {precondition(dot(n,midpoint)>0.99)}
            midpoint=n
        }
        print("PASS Cards opposing wrist turns, stable back, return and half-turn jitter",fps,"Hz")
    }
}

// Test plane angles independently from face direction and perspective.
private func testCardPlanes() {
    let up=XYZ(0,-1,0)
    func seat(_ x:Float,_ angle:Float)->PalmContact {
        PalmContact(point:XYZ(x,0.11,0.85),normal:XYZ(sin(angle),0,-cos(angle)),up:up,radius:0.04)
    }
    func row(_ left:Float,_ right:Float)->[PalmContact] {
        let a=seat(-0.20,left),b=seat(0.55,right)
        var turns=CardTurns(),history=BlendHistory()
        let blend=history.make(a,b,0,cards:true)
        let planes=CardPlanes(a,b)
        turns.begin(0,11)
        return (0...10).map { i in
            let slot=CardFan(11).slot(i)
            let u=slot.fraction
            let target=blend.pose(u,a.point+(b.point-a.point)*u,0.04)
            let shown=turns.orient(target,slot.layer,planes,u)
            precondition(shown.point==target.point && dot(shown.up,up)>0.999)
            if slot.layer<2 {precondition(shown.normal==target.normal)}
            return shown
        }
    }
    // Parallel planes can be oblique: they must not turn toward the
    // camera or collapse to a zero-width strip away from image centre.
    for tilt:Float in [-0.7,-0.2,0,0.2,0.7] {
        let a=Float.pi/2+tilt
        let cards=row(a,a-Float.pi)
        for c in cards {
            precondition(abs(dot(c.normal,cards[0].normal))>0.9999)
        }
        let widths=cards.map {abs(dot($0.normal,normalize($0.point)))}
        precondition(widths.max()!-widths.min()!>0.1)
    }
    // Move only the right wrist a few degrees at a time. There must be
    // no flat zone, and the cards nearer that wrist must respond more.
    let base=row(.pi/2,-.pi/2)
    var prior:Float=0
    for i in 1...15 {
        let delta=Float(i)*Float.pi/180
        let tilted=row(.pi/2,-.pi/2+delta)
        let changes=zip(base,tilted).map{length(cross($0.normal,$1.normal))}
        precondition(changes[5]>prior && changes[8]>changes[5] && changes[5]>changes[2])
        precondition(changes[5]-prior<0.013)
        prior=changes[5]
    }
    print("PASS Cards continuous wrist tilt, off-axis perspective, independent endpoints and oblique parallel planes")
}

// Isolate shape from hand travel. Both seats stay fixed while the
// measured axes wobble, briefly fail, or make a sustained turn.
private func testCardBend(_ k:MetricK) {
    func palm(_ x:Float,_ roll:Float,_ turn:Float)->PalmFit {
        let axis=XYZ(cos(roll)*cos(turn),sin(roll)*cos(turn),sin(turn))
        let up=XYZ(sin(roll),-cos(roll),0)
        return PalmFit(center:XYZ(x,0,0.85),across:axis,up:up,normal:cross(axis,up),quality:1)
    }
    func seat(_ h:PalmFit)->PalmContact {
        PalmContact(point:h.center,normal:h.normal,up:h.up,radius:0.035)
    }
    for fps in [30,60,120] {
        var guide=DisplayGuide()
        func sample(_ frame:Int,_ roll:Float,_ turn:Float)->XYZ {
            let l=palm(-0.31,roll,-turn),r=palm(0.31,-roll,turn)
            let raw=SpaceBezier(l,r,k,1,true,cards:true)!
            let t=Double(frame)/Double(fps)
            let curve=guide.update(seat(l),seat(r),raw,t,false,false,cards:true).2
            precondition(distance(curve.a,l.center)<0.00001 && distance(curve.d,r.center)<0.00001)
            return curve.cardPath(k,1,heldSpan:guide.cardSpan).point(0.5)
        }
        for offset:Float in [0,.pi/2] {
            guide=DisplayGuide()
            var y=[Float]()
            for i in -fps...fps {
                let angle=offset+0.027*sin(6*Float.pi*Float(i)/Float(fps))
                let p=sample(i,angle,0)
                if i>=0 {y.append(k.project(p).y)}
            }
            precondition(y.max()!-y.min()! < (offset==0 ? 6:1))
        }
        guide=DisplayGuide()
        let base=sample(0,0,0)
        precondition(distance(sample(1,0,0.52),base)<0.0001)
        precondition(distance(sample(2,0,0),base)<0.0001)
        var bent=base
        for i in 3...(2+fps/5) {bent=sample(i,0,0.34)}
        precondition(base.z-bent.z>0.080)
        let reset=sample(fps,0,0)
        precondition(distance(reset,base)<0.0001)

        // Low-frequency sway can pass through a conventional low-pass
        // filter. Check the held shape, then a deliberate gradual turn.
        guide=DisplayGuide()
        for i in 0...2*fps {
            let phase=Float.pi*Float(i)/Float(fps)
            let p=sample(i,0.026*sin(2*phase),0.035*sin(phase))
            precondition(distance(p,base)<0.002)
        }
        var deliberate=base
        for i in 1...fps {
            deliberate=sample(2*fps+i,0,0.34*Float(i)/Float(fps))
        }
        precondition(base.z-deliberate.z>0.055)

        // The anchors keep moving while the pitch holds. A gradual pull
        // must still release the fan even at low instantaneous velocity.
        guide=DisplayGuide()
        var deal=CardDeal(),lastWidth:Float=0
        func spread(_ frame:Int,_ width:Float)->CardFan {
            let l=palm(-width/2,0,0),r=palm(width/2,0,0)
            let raw=SpaceBezier(l,r,k,1,true,cards:true)!
            let t=Double(frame)/Double(fps)
            let curve=guide.update(seat(l),seat(r),raw,t,false,false,cards:true).2
            lastWidth=distance(curve.a,curve.d)
            return deal.step(guide.cardSpan!,t)
        }
        let rest=spread(0,0.64)
        var high:Float=0,low:Float=1
        for i in 1...2*fps {
            let fan=spread(i,0.64+0.010*sin(Float.pi*Float(i)/Float(fps)))
            precondition(abs(fan.intervals-rest.intervals)<0.001)
            low=min(low,lastWidth);high=max(high,lastWidth)
        }
        precondition(high-low>0.018)
        var last=rest
        for i in 1...2*fps {
            let fan=spread(2*fps+i,0.64+0.075*Float(i)/Float(fps))
            let advance=fan.intervals-last.intervals
            precondition(advance >= -0.001 && advance*Float(fps)<6)
            last=fan
        }
        precondition(last.intervals-rest.intervals>2.9)
    }
    print("PASS Cards wrist jitter, ambiguous axis, spike rejection, sustained turn and reset at 30/60/120 Hz")
    print("PASS Cards slow sway, fixed pitch with moving seats, gradual pull and turn at 30/60/120 Hz")
}

/// Reuse the two open hands, camera intrinsics, black video frame and
/// offscreen Metal renderer from TestSpatial. Return the live card fan
/// scene so both spatial modes run exactly the same metric occlusion tests.
func testCards(_ hands:[Hand],_ k:MetricK,
               step:(inout SpatialGesture,Int,[Hand])->Scene,
               render:(Scene)->[UInt8])->Scene {
    let preview=Scene.preview(0,.cards)
    testCardTurns()
    testCardPlanes()
    testCardBend(k)
    // Relative depth and shoulder height must not bias the end gaps.
    var worstGap:Float=0
    for dz:Float in [-0.35,0,0.35] {
        for dy:Float in [-0.18,0,0.18] {
            for width:Float in [0.15,0.36,0.47,0.65,1.01] {
                let a=XYZ(-width/2,0.04,0.85)
                let d=XYZ(width/2,0.04+dy,0.85+dz)
                let path=SpaceBezier(a,a+(d-a)/3,d-(d-a)/3,d).cardPath(k,1)
                let left=path.a-a,right=path.d-d
                worstGap=max(worstGap,abs(length(left)-length(right)))
                precondition(dot(left,d-a)>0 && dot(right,a-d)>0)
                precondition(dot(path.d-path.a,d-a)>0)
            }
        }
    }
    precondition(worstGap<0.00001)
    // Simulate abrupt changes, including reversing in mid-deal.
    for fps in [30,60,120] {
        var motion=CardDeal()
        var previous=motion.step(0.16,0)
        var tick=0
        for (target,frames) in [(1.1,fps/5),(0.16,fps/10),(1.1,fps),(0.16,fps)] {
            for _ in 0..<frames {
                tick+=1
                let next=motion.step(Float(target),Double(tick)/Double(fps))
                let delta=next.intervals-previous.intervals
                precondition(abs(delta)*Float(fps)<=30.01)
                precondition(target>1 ? delta >= -0.0001:delta <= 0.0001)
                precondition(next.slot(0).layer==0 && next.slot(next.count-1).layer==1)
                previous=next
            }
            if frames==fps {precondition(previous.count==(target>1 ? 18:3))}
        }
    }
    print("PASS Card reversals 30/60/120 Hz, 45 sloped chords. Worst clearance difference (mm)",worstGap*1000)
    // A real sweep supplies intermediate palm positions. It must reverse
    // on the next sample even if the previous frame was mid-deal.
    for fps in [30,60,120] {
        let n=fps/4
        var motion=CardDeal(),previous=motion.step(0.19,0)
        var worst:Float=0,overlap=false
        for tick in 1...2*n {
            let u=Float(n-abs(n-tick))/Float(n)
            let span:Float=0.19+0.75*u
            let fan=motion.step(span,Double(tick)/Double(fps))
            var reference=CardDeal()
            let target=reference.step(span,0)
            worst=max(worst,abs(fan.intervals-target.intervals))
            let delta=fan.intervals-previous.intervals
            precondition(tick<=n ? delta >= -0.001:delta <= 0.001)
            if tick==n {precondition(fan.count==18)}
            if tick==n+1 {precondition(delta < -0.1)}
            let slots=(0..<fan.count).map{fan.slot($0)}
            precondition(slots[0].opacity==1 && slots[1].opacity==1 && slots.last!.opacity==1)
            precondition(Set(slots.map{$0.layer}).count==fan.count)
            if slots.filter({$0.opacity>0.01 && $0.opacity<0.99}).count>=2 {overlap=true}
            previous=fan
        }
        precondition(worst<0.15 && overlap)
        let afterGap=motion.step(0.90,Double(2*n)/Double(fps)+0.12)
        precondition(afterGap.intervals-previous.intervals<=1.001)
        var hold=CardDeal()
        let rest=hold.step(0.62,0)
        for i in 1...fps {
            let next=hold.step(i%2==0 ? 0.6207:0.6193,Double(i)/Double(fps))
            precondition(abs(next.intervals-rest.intervals)<0.01)
        }
        print("PASS fast pull, reversal, fade, gap and hold",fps,"Hz, largest pitch error (cards)",worst)
    }
    // Sweep the requested count in both directions. New cards may
    // overlap a neighbour, but neither endpoint may fade or migrate.
    var previousWeight:Float?,fading=false
    for stepIndex in 0...5600 {
        let fan=CardFan(Float(2800-abs(stepIndex-2800))*0.01)
        precondition((3...18).contains(fan.count))
        let left=fan.slot(0),right=fan.slot(fan.count-1)
        precondition(left.fraction==0 && right.fraction==1)
        precondition(left.opacity==1 && right.opacity==1)
        var weight=left.opacity
        for i in 1..<fan.count {
            let slot=fan.slot(i)
            precondition(fan.slot(i-1).fraction<=slot.fraction)
            precondition((0...1).contains(slot.opacity))
            if slot.opacity>0 && slot.opacity<1 {fading=true}
            weight+=slot.opacity
        }
        // Compare the total opacity rather than slot indices, which can
        // change when an interior card enters or leaves the fan.
        if let previousWeight {precondition(abs(weight-previousWeight)<0.15)}
        previousWeight=weight
    }
    precondition(fading && CardFan(30).count==18)
    func checkDeck(_ input:Scene) {
        precondition((1...18).contains(input.ice.count) && input.faces.isEmpty)
        precondition(input.ice.allSatisfy{$0.isCard && $0.isPlate && $0.surface.z>0 && $0.pose.z>0})
    }
    // Reconstruct the printed long axis using the same basis as cardVertex.
    func longAxis(_ card:SnowSprite)->XYZ {
        let axis=card.surface.lowHalf
        let x=XYZ(axis*cos(card.style.z),-sin(card.style.z))
        let y=XYZ(-axis.y,axis.x,0)
        return x*cos(card.pose.w)+y*sin(card.pose.w)
    }
    for (scene,count) in [(preview,5),(Scene.preview(3,.cards),18),(Scene.preview(6,.cards),5)] {
        checkDeck(scene)
        precondition(scene.ice.count==count)
        precondition(scene.ice.allSatisfy { (cos($0.style.z)<0) == (count==18) })
        precondition(scene.ice.allSatisfy { longAxis($0).y < -0.9999 })
    }
    for mode in Mode.allCases where mode != .cards {
        for t:Double in [0,3.6,5.8] {
            precondition(!Scene.preview(t,mode).ice.contains{$0.isCard})
        }
    }

    var live=SpatialGesture(),base=SpatialGesture()
    live.cards=true
    base.cards=true
    base.tracker.flakeScale=1
    precondition(live.tracker.flakeScale==1.25)
    var deck=Scene(faces:[]),small=Scene(faces:[])
    for frame in 0..<60 {
        deck=step(&live,frame,hands)
        small=step(&base,frame,hands)
        precondition(deck.ice.allSatisfy{$0.isCard})
    }
    checkDeck(deck)
    checkDeck(small)
    precondition(deck.ice.allSatisfy {longAxis($0).y < -0.999})
    // Turn only the extended fingers, leaving both wrists and knuckles
    // unchanged. A curled index finger must not tip the rest of the fan.
    for (left,right):(Float,Float) in [(0.30,0.30),(-0.32,0.24)] {
        var input=hands,gesture=SpatialGesture()
        gesture.cards=true
        for i in input.indices {
            let angle=i==0 ? left:right
            let direction=V(sin(angle),-cos(angle))
            for m in [5,9,13,17] {
                for j in 1...3 {input[i].p[m+j]=input[i].p[m]+direction*Float(j*42)}
            }
            input[i].p[8]=input[i].p[6]
        }
        var worst:Float=0
        for frame in 0..<40 {
            let row=step(&gesture,frame,input)
            if frame<4 {continue}
            checkDeck(row)
            for card in row.ice {
                let s=(card.handoff.x+1)*0.5
                let expected=left+(right-left)*(0.58*s+0.42*smooth(s))
                let direction=XYZ(sin(expected),-cos(expected),0)
                let axis=longAxis(card)
                worst=max(worst,atan2(length(cross(axis,direction)),dot(axis,direction)))
            }
        }
        print("Cards long-edge error (degrees)",worst*180/Float.pi)
        precondition(worst<0.01)
    }
    precondition(deck.ice.count>=5 && small.ice.count==deck.ice.count)
    precondition(live.tracker.rendered && live.tracker.fresh==2 && !live.bursting)
    for (a,b) in zip(small.ice,deck.ice) {
        precondition(distance(a.center,b.center)<0.001)
        precondition(abs(a.orbit.z-b.orbit.z)<0.0001)
        precondition(abs(b.pose.z/a.pose.z-1.25)<0.0001)
        precondition(abs(b.surface.z/a.surface.z-1.25)<0.0001)
    }
    func checkEnds(_ input:Scene,_ tracker:SpatialTracker,defaultSpan:Bool=false) {
        guard let l=tracker.seatL,let r=tracker.seatR,let first=input.ice.first,let last=input.ice.last
        else {preconditionFailure("Missing card anchors")}
        let a=k.unproject(first.center,(1+first.orbit.z)*tracker.zRef)-l.point
        let b=k.unproject(last.center,(1+last.orbit.z)*tracker.zRef)-r.point
        precondition(abs(length(a)-length(b))<0.0005)
        precondition(dot(a,r.point-l.point)>0 && dot(b,l.point-r.point)>0)
        precondition(first.style.y==1 && last.style.y==1)
        if defaultSpan {
            // This hand fixture measured 140.904 mm on both sides in 0.5.39.
            for gap in [a,b] {precondition(abs(length(gap)-0.070452)<0.0005)}
            precondition(distance(first.center,k.project(l.point))>110)
            precondition(a.y<0 && a.z<0 && b.x<0)
            print("Card clearance L/R (mm)",length(a)*1000,length(b)*1000)
        }
    }
    precondition(abs(live.tracker.zRef-0.72)<0.005)
    checkEnds(deck,live.tracker,defaultSpan:true)
    checkDeck(step(&base,60,[hands[0]]))
    precondition(base.tracker.predicted)

    // Move both palms symmetrically, leaving the same depth, orientation
    // and hand width throughout. Allow hysteresis while new cards appear.
    var fan=SpatialGesture(),tick=0
    fan.cards=true
    func spread(_ span:Float)->Scene {
        var pair=hands
        for i in pair.indices {
            let target=k.principal.x+(i==0 ? -span:span)*0.5
            let delta=V(target-pair[i].palm.x,0)
            pair[i].p=pair[i].p.map{$0+delta}
        }
        let result=step(&fan,tick,pair)
        tick+=1
        precondition(result.ice.count<=18 && result.ice.allSatisfy{$0.isCard})
        if tick>=48 {checkEnds(result,fan.tracker)}
        return result
    }
    func settle(_ span:Float)->Scene {
        for _ in 0..<48 {_=spread(span)}
        let held=spread(span)
        checkDeck(held)
        for _ in 0..<24 {
            let next=spread(span)
            precondition(next.ice.count==held.ice.count)
            for (a,b) in zip(next.ice,held.ice) {precondition(distance(a.center,b.center)<2)}
        }
        return held
    }
    let near:Float=380,wide:Float=1500
    let closed=settle(near)
    for i in 1...54 {_=spread(near+(wide-near)*Float(i)/54)}
    let open=settle(wide)
    for i in 1...54 {_=spread(wide-(wide-near)*Float(i)/54)}
    let returned=settle(near)
    let low=closed.ice.count,high=open.ice.count,end=returned.ice.count
    precondition(high<=18 && high>=max(low,end)+3 && abs(end-low)<=1)
    precondition(distance(closed.ice[0].center,returned.ice[0].center)<2)
    precondition(distance(closed.ice.last!.center,returned.ice.last!.center)<2)
    print("Card counts near / wide / returned",low,high,end)

    // Isolate one card on black and rotate it through 180°. Count colour
    // regions, not individual artwork pixels or a fixed shader checksum.
    guard let image=deck.video else {preconditionFailure("Missing test frame")}
    let width=CVPixelBufferGetWidth(image),height=CVPixelBufferGetHeight(image)
    func face(_ tilt:Float) {
        var card=preview.ice[2]
        card.pose=SIMD4<Float>(Float(width)/2,Float(height)/2,180,0)
        card.surface.lowHalf=V(1,0)
        card.surface.z=card.radius/k.fx
        card.orbit.lowHalf = .zero
        card.orbit.z=0
        card.style.z=tilt
        var scene=Scene(video:image,faces:[],ice:[card])
        let pixels=render(scene)
        precondition(pixels.count==width*height*4)
        // Compare the same frame before, during and after a finish switch.
        scene.pinkCards=true
        let pink=render(scene)
        scene.pinkCards=false
        precondition(render(scene)==pixels)
        func rosePixels(_ bytes:[UInt8])->Int {
            var count=0
            for i in stride(from:0,to:bytes.count,by:4) {
                if Int(bytes[i+2])>Int(bytes[i])+16 && bytes[i]>bytes[i+1] {count+=1}
            }
            return count
        }
        precondition(rosePixels(pink)>5000 && rosePixels(pixels)<100)
        if tilt==0 {
            scene.pinkCards=true
            let burst=SnowArt(ice:[card]).shatter(0.15)
            for kind:Float in [1,2] {
                scene.ice=burst.ice.filter{$0.style.w==kind}
                precondition(rosePixels(render(scene))>50)
            }
        }
        var blue=0,bright=0,navy=0,core=0
        for y in -200...200 {for x in -200...200 {
            let i=4*((height/2+y)*width+width/2+x)
            let b=Int(pixels[i]),g=Int(pixels[i+1]),r=Int(pixels[i+2])
            if b>r+12 && b>30 {
                blue+=1
                if b<160 && g<120 {navy+=1}
            }
            if x*x+y*y<70*70 && b>140 && g>100 && b>=r {bright+=1}
            if x*x+y*y<50*50 && b>145 && g>95 {core+=1}
        }}
        print("Card tilt",tilt,"blue / dark blue / bright center pixels",blue,navy,bright)
        precondition(blue>2000 && navy>500 && bright>40)
        // The reverse encloses an empty field, while the star face has
        // silver facets reaching into that same field.
        precondition(cos(tilt)>0 ? core<15:core>200)
    }
    face(0)
    face(.pi)
    print("PASS Cards pink front, reverse, flash, shards and reversible palette switch")

    // Fix pose and light phase. Sample the foil inside the corners so
    // independently animated glints cannot affect the comparison.
    func printRegions(_ layer:Int,_ tilt:Float)->(centre:[UInt8],trim:[UInt8]) {
        var card=preview.ice[2]
        card.pose=SIMD4<Float>(Float(width)/2,Float(height)/2,180,-Float.pi/2)
        card.surface.lowHalf=V(1,0)
        card.surface.z=0.001
        card.orbit = .zero
        card.style.z=tilt
        card.handoff.y=Float(layer)
        let pixels=render(Scene(video:image,faces:[],ice:[card]))
        var centre=[UInt8](),trim=[UInt8]()
        for y in -166...166 {for x in -72...72 {
            let g=pixels[4*((height/2+y)*width+width/2+x)+1]
            if abs(y)<111 {centre.append(g)}
            if abs(y)>125 && abs(x)<30 {trim.append(g)}
        }}
        return (centre,trim)
    }
    let fronts=(0...3).map{printRegions($0,.pi)}
    let back=printRegions(0,0)
    func difference(_ a:[UInt8],_ b:[UInt8])->Int {
        zip(a,b).filter{abs(Int($0)-Int($1))>10}.count
    }
    for i in 0...2 {
        let a=fronts[i],b=fronts[(i+1)%3]
        precondition(zip(a.centre,b.centre).filter{abs(Int($0)-Int($1))>35}.count>600)
        let reverse=printRegions(i,0)
        print("Motif",i,"differences in pixels: centre, trim, reverse, repeat",
              difference(a.centre,b.centre),difference(a.trim,b.trim),difference(reverse.centre,back.centre),
              difference(fronts[0].centre,fronts[3].centre))
        precondition(a.trim.contains{$0>100} && difference(a.trim,b.trim)<10)
        precondition(difference(reverse.centre,back.centre)<20)
    }
    precondition(difference(fronts[0].centre,fronts[3].centre)<20)
    print("PASS Cards three distinct centre emblems, shared trim, common reverse and stable cycle")

    // Inspect every frame including the first mixed frame, when intact
    // cards can still coexist with fragments and the impact flash.
    var fist=hands[1]
    for i in [8,12,16,20] {fist.p[i]=fist.p[i-2]}
    var burst=false,shards=false
    for frame in 60..<168 {
        let result=step(&live,frame,[hands[0],fist])
        if live.bursting {
            burst=true
            precondition(result.snowMesh.isEmpty)
            for item in result.ice where !item.isCard {
                precondition(!item.isPlate && (item.style.w==1 || item.style.w==2))
                if item.style.w==2 {shards=true}
            }
        } else if burst {precondition(result.ice.isEmpty)}
        else {checkDeck(result)}
    }
    precondition(burst && shards && !live.bursting)
    print("PASS variable card fan, scale, palm clearance, brief hand loss, front and back, fist shatter")
    return deck
}
