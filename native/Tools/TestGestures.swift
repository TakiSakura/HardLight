import Foundation

// Synthetic hands in mirrored pixel space. Recordings and cameras are not needed.
func pose(_ x:Float,_ y:Float,_ gap:Float=8,_ closed:Bool=false)->Hand {
    var p=[V](repeating:V(x,y),count:21)
    p[0]=V(x,y+60)
    p[5]=V(x-25,y+8);p[9]=V(x,y+8);p[17]=V(x+25,y+8)
    for k in [8,12,16,20] {
        p[k-2]=V(x,y-12)
        p[k]=V(x+Float(k-12)*3,closed ? y+7:y-45)
    }
    p[4]=V(x-gap/2,y);p[8]=V(x+gap/2,y)
    return Hand(p:p,z:[Float](repeating:0,count:21))
}
@main struct Test {
    static func main(){
        for swap in [false,true] {
            var gesture=Gesture(swap:swap),n=0
            func tick(_ hands:[Hand],_ count:Int){
                for _ in 0..<count {
                    n+=1
                    gesture.update(n%2==0 ? Array(hands.reversed()):hands,Double(n)/60)
                }
            }
            let left:Float=swap ? 1:-1
            func pair(_ offset:Float,_ lift:Float=0,_ gap:Float=8)->[Hand] {
                [pose(450-left*offset,300-lift),pose(450+left*offset,300,gap)]
            }
            tick(pair(60),10);precondition(gesture.stage == .draw)
            tick(pair(60,160),10);precondition(gesture.stage == .stretch)
            tick(pair(60,160,95),10);precondition(gesture.opened)
            tick([],4);precondition(!gesture.shapes.isEmpty)
            tick(pair(28),12);precondition(gesture.stage == .weave)
            tick(pair(190),12);precondition(gesture.stage == .fold)
            // Contract, shift and tilt both rims, briefly lose tracking and
            // expand again. The shared vertex must follow the moving midpoint.
            func checkJoin() {
                let rims=gesture.visible.map{$0.rim}
                let center=(avg(rims[0])+avg(rims[1]))*0.5
                precondition(gesture.shapes.count==6)
                for (i,face) in gesture.shapes.enumerated() {
                    precondition(face.ab.lowHalf==center)
                    precondition(face.ab.highHalf==rims[i/3][i%3])
                    precondition(face.info.lowHalf==rims[i/3][(i+1)%3])
                }
            }
            for i in 0..<80 {
                var moving=pair(92+Float(abs(i-40))*2,Float(i-40)*2)
                for k in moving.indices {
                    moving[k].p=moving[k].p.map{$0+V(Float(i),Float(i%8))}
                    moving[k].p[9].x+=Float(i-40)
                    moving[k].z[5]=Float(i-40)
                }
                tick(moving,1)
                precondition(gesture.stage == .fold)
                checkJoin()
                if i==29 {
                    tick([],2)
                    precondition(gesture.shapes.allSatisfy{$0.ab.lowHalf==gesture.shapes[0].ab.lowHalf})
                }
            }
            for _ in 0..<16 {
                tick(pair(35),1)
                checkJoin()
                if gesture.stage == .transfer {break}
            }
            precondition(gesture.stage == .transfer)
            precondition(gesture.seal.count==6 && gesture.seal[0].ab.lowHalf==gesture.seal[3].ab.lowHalf)
            tick([pose(440,300,90)],45);precondition(gesture.stage == .hold)
            precondition(gesture.shapes[0].ab.lowHalf != gesture.shapes[3].ab.lowHalf)
            tick([],35);precondition(gesture.shapes.count==6)
            tick([pose(440,300,10,true)],18);precondition(gesture.stage == .done)
            tick(pair(55),10);precondition(gesture.stage == .draw)
        }
        print("PASS: moving shared apex, attached rims, sealed crystal, gesture sequence, hand order, swapped roles, dropout, release and restart")
    }
}
