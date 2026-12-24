import Foundation
import simd

/// 60 Hz tracker-only comparison. The two pipelines receive identical
/// observations, including jitter. Ground truth excludes observation noise.
func testMotion() {
    let k=MetricK(SIMD4<Float>(1550,1550,960,720))!
    let z:Float=0.72, height:Float=0.084, width:Float=0.065
    let confidence=[UInt8](repeating:2,count:256*192)
    let up=XYZ(0,-1,0)
    var random:UInt32=0x7151A
    func noise()->Float {
        random=random &* 1664525 &+ 1013904223
        return Float(random >> 8)/8388608-1
    }
    func hand(_ uv:V,_ side:Float)->Hand {
        let center=k.unproject(uv,z)
        let wrist=center-up*(0.565*height)
        let row=XYZ(side,0,0)
        var joints=[XYZ](repeating:wrist,count:21)
        for f in 0..<4 {
            let mcp=wrist+up*height+row*(width*(0.5-Float(f)/3))
            for j in 0..<4 {joints[5+4*f+j]=mcp+up*(0.021*Float(j))}
        }
        for j in 0..<4 {
            let i=Float(j)
            let dx:Float=0.026+0.011*i,dy:Float=0.024+0.012*i
            joints[1+j]=wrist+up*dy+row*dx+XYZ(0,0,-0.004)
        }
        let shift=V(noise(),noise())*1.9
        let pixels=joints.map{k.project($0)+shift+V(noise(),noise())*1.0}
        let rel=joints.map{($0.z-wrist.z)*k.fx/z+noise()*1.8}
        return Hand(p:pixels,z:rel)
    }
    struct Stats {
        var common=[Float](),opposite=[Float](),turn=[Float](),hold=[Float](),steps=[Float]()
        var previous:[V]?,lastStep:[V]?
        var rough=[Float]()
        var missing=0
        mutating func record(_ path:SpaceBezier?,_ k:MetricK,_ truth:[V],_ i:Int){
            guard i>=0 else{return}
            guard let path else{missing+=1;previous=nil;return}
            let p=[k.project(path.a),k.project(path.d)]
            guard p.allSatisfy({$0.x.isFinite && $0.y.isFinite}) else{missing+=1;previous=nil;return}
            if let previous {
                let step=[p[0]-previous[0],p[1]-previous[1]]
                if let lastStep,i<72 && i>=4 && ![10,30,40,48,64].contains(where:{i>$0 && i<=$0+4}) {
                    for j in 0...1 {rough.append(distance(step[j],lastStep[j]))}
                }
                lastStep=step
            }
            for j in 0...1 {
                let error=distance(p[j],truth[j])
                if i<40 {common.append(error)}
                else if i<72 {opposite.append(error)}
                if [10,30,40,48,64,72].contains(where:{i >= $0 && i < $0+4}) {turn.append(error)}
                if i>=90 {
                    hold.append(error)
                    if i>90,let previous {steps.append(distance(previous[j],p[j]))}
                }
            }
            previous=p
        }
        func report(_ label:String) {
            func pair(_ a:[Float])->String {
                if a.isEmpty {return "n/a"}
                let p95=a.sorted()[Int(ceil(0.95*Double(a.count)))-1]
                return String(format:"%.2f/%.2f",a.reduce(0,+)/Float(a.count),p95)
            }
            print("motion \(label) 60Hz px mean/p95 common \(pair(common)) opposite \(pair(opposite)) turn/stop \(pair(turn)) hold \(pair(hold)) hold-step \(pair(steps)) steady-sweep second diff \(pair(rough)) missing \(missing)/150")
        }
    }
    // Piecewise constant speed, one-frame reversal. 33 px/frame common
    // translation and 30 px/frame opposing translation. Never cross hands.
    func triangle(_ i:Int,_ q:Int)->Float {
        let f=Float(i)/Float(q)
        if f<1 {return f}
        if f<3 {return 2-f}
        return f-4
    }
    var a=SpatialTracker(),b=SpatialTracker()
    a.enhanced=true;b.enhanced=true
    a.rapid=false;b.rapid=true
    var sa=Stats(),sb=Stats()
    for i in -60..<150 {
        let common:V=(0..<40).contains(i) ? V(314,104)*triangle(i,10):.zero
        let diff:V=(40..<72).contains(i) ? V(218,-98)*triangle(i-40,8):.zero
        let truth=[V(570,720)+common+diff,V(1350,720)+common-diff]
        let hands=[hand(truth[0],1),hand(truth[1],-1)]
        let pair=DuoPair(hands)
        let time=2+Double(i)/60
        let depth=[Float](repeating:z+0.0012*noise(),count:256*192)
        depth.withUnsafeBufferPointer { d in
            confidence.withUnsafeBufferPointer { q in
                a.update(hands,pair,k,d.baseAddress!,q.baseAddress,time,1)
                b.update(hands,pair,k,d.baseAddress!,q.baseAddress,time,1)
            }
        }
        sa.record(a.path,k,truth,i)
        sb.record(b.path,k,truth,i)
    }
    sa.report("baseline");sb.report("rapid")
    func mean(_ v:[Float])->Float {v.reduce(0,+)/Float(v.count)}
    precondition(sb.missing==0 && sa.missing==0)
    precondition(mean(sb.common)<0.35*mean(sa.common) && mean(sb.opposite)<0.35*mean(sa.opposite))
    precondition(mean(sb.turn)<0.55*mean(sa.turn) && mean(sb.steps)<mean(sa.steps))
    precondition(mean(sb.rough)<mean(sa.rough))
}
