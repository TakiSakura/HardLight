import Foundation
import simd

// Re-acquire either hand at a different location as the fan fades.
// Feed capture time, not wall time, so the test also covers 30/120 Hz.
func testCardRecovery(_ hands:[Hand],_ k:MetricK,_ map:[Float],_ q:[UInt8]) {
    for fps in [30,60,120] {
        var peak:Float=0
        for side in 0...1 {
            for seconds in [0.2,0.25,0.35,0.4,0.433,0.5] {
                let lost=Int((seconds*Double(fps)).rounded())
                var g=SpatialGesture(),tick=0
                g.cards=true
                func step(_ input:[Hand])->[SnowSprite] {
                    defer {tick+=1}
                    return map.withUnsafeBufferPointer { z in
                        q.withUnsafeBufferPointer { quality in
                            g.step(input,Double(tick)/Double(fps),nil,z.baseAddress!,k,quality.baseAddress,1).ice
                        }
                    }
                }
                for _ in 0..<fps {_=step(hands)}
                var previous=[SnowSprite]()
                for _ in 0..<lost {previous=step([hands[1-side]])}
                var moved=hands
                let dx:Float=side==0 ? -100:100
                moved[side].p=moved[side].p.map {$0+V(dx,0)}
                let first=step(moved)
                if seconds>0.45 {
                    precondition(previous.isEmpty && first.isEmpty)
                    for _ in 0..<fps/2 {previous=step(moved)}
                    precondition(previous.first?.style.y==1)
                    continue
                }
                precondition(previous.count==7 && first.count==previous.count)
                for (a,b) in zip(previous,first) {
                    precondition(distance(a.center,b.center)<0.1 && abs(a.style.y-b.style.y)<0.001)
                }
                let index=side==0 ? 0:first.count-1
                let start=first[index].center.x
                previous=first
                for i in 1...fps/3 {
                    let next=step(moved)
                    let a=side==0 ? previous.first!:previous.last!
                    let b=side==0 ? next.first!:next.last!
                    let shift=distance(a.center,b.center)
                    peak=max(peak,shift)
                    precondition(shift<Float(1600)/Float(fps))
                    precondition(abs(next.count-previous.count)<=1)
                    precondition(b.style.y>=a.style.y-0.001 && b.style.y-a.style.y<13/Float(fps))
                    if Double(i)/Double(fps)>=0.12 {precondition(b.style.y==1)}
                    previous=next
                }
                let end=side==0 ? previous.first!:previous.last!
                precondition(abs(end.center.x-start-dx)<12 && previous.count>=8)
            }
        }
        print("PASS Cards rejoin, left/right, 200–500 ms, 100 px travel",fps,"Hz, peak step px",peak)
    }
}
