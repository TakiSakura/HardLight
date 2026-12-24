import Foundation
import simd

// Backup for an unobservable palm plane. A depth observation on a finger
// votes for the palm depth after accounting for that joint's model offset.
struct WholeHand {
    var edge=false,reversed=false
    var resolved=false
    private var flipCount=0
    private var turnSign:Float=0
    private struct Vote {
        var depth,weight,optical:Float
        var joint:Int
    }
    mutating func read(_ h:Hand,_ k:MetricK,_ z:UnsafePointer<Float>,_ q:UnsafePointer<UInt8>?,_ side:Float)->PalmFit? {
        guard h.p.count>=21,h.z.count>=21 else{return nil}
        let p=h.p
        let axis=avg([p[5],p[9],p[13],p[17]])-p[0]
        let size=length(axis)
        guard size>10,size<1400 else{return nil}
        let along=axis/size
        let transverse=V(-along.y,along.x)
        let width=dot(p[5]-p[17],transverse)/size
        let knuckles=dot(p[9]-p[13],transverse)/size
        let thumb=dot((p[1]+p[2])*0.5-h.palm,transverse)/size
        let winding=width+0.34*knuckles+0.20*min(0.65,max(-0.65,thumb))
        let sign:Float=winding>=0 ? 1 : -1
        edge=abs(width)<(edge ? 0.39:0.29)
        // Mirrored preview: for an uncrossed left hand the index
        // knuckle is right of the little knuckle when the palm faces us.
        // Camera roll cancels because all tests use the hand's own axes.
        if !edge && abs(winding)>0.39 && width*sign>0.27 && knuckles*sign > -0.04 && h.closed<=2 {
            let back=sign*side<0
            if !resolved {
                if reversed != back {flipCount=0}
                reversed=back;flipCount+=1
                if flipCount>=4 {resolved=true;flipCount=0}
            } else if reversed != back {
                flipCount+=1
                if flipCount>=3 {reversed=back;flipCount=0}
            } else {flipCount=0}
        } else {flipCount=0}
        let direction=resolved ? side*(reversed ? -1:1):sign
        let palmZ=(h.z[0]+h.z[5]+h.z[9]+h.z[13]+h.z[17])*0.20
        func offset(_ j:Int)->Float {
            let d=h.z[j]-palmZ
            return d.isFinite ? max(-2*size,min(2*size,d)):0
        }
        var votes=[Vote]()
        votes.reserveCapacity(45)
        func sample(_ xy:V,_ dz:Float,_ weight:Float,_ joint:Int) {
            guard xy.x>=0,xy.x<1920,xy.y>=0,xy.y<1440 else{return}
            let x=255-Int(xy.x/7.5),y=Int(xy.y/7.5)
            var values=[Float]()
            var reliable=0
            for b in max(0,y-1)...min(191,y+1) {
                for a in max(0,x-1)...min(255,x+1) {
                    let i=b*256+a,d=z[i],c=q?[i] ?? 1
                    if c>0 && d>0.16 && d<3.8 {
                        values.append(d)
                        if c>=2 {reliable+=1}
                    }
                }
            }
            guard values.count>=3 else{return}
            values.sort()
            // Favor near support for narrow fingers, excluding isolated specks.
            let d=values[max(1,values.count/3)]
            let support=values.filter{abs($0-d)<0.028}.count
            guard support>=3 else{return}
            let corrected=d/(1+max(-0.28,min(0.28,dz/k.fx)))
            let w=weight*(0.6+0.4*Float(reliable)/Float(values.count))*min(1,Float(support)/6)
            votes.append(Vote(depth:corrected,weight:w,optical:d,joint:joint))
        }
        sample(h.palm,0,2.0,-1)
        for i in 0..<21 {
            let rank=i==0 ? 0:(i-1)%4
            let base=rank==0
            let parent=base ? 0:i-1
            var w:Float=base ? 1.4:rank==1 ? 0.64:rank==2 ? 0.32:0.20
            if i>0 && i<=4 {w*=0.56}
            if !base && dot(p[i]-p[parent],along)<0 {w*=0.38}
            sample(p[i],offset(i),w,i)
            if i>0 {
                let t:Float=base ? 0.62:0.5
                let pos=p[parent]+t*(p[i]-p[parent])
                sample(pos,offset(parent)*(1-t)+offset(i)*t,w*0.88,21+i)
            }
        }
        guard votes.count>=3 else{return nil}
        // Robust consensus of depth-corrected joints, with a weak preference
        // for foreground if two clusters have comparable support.
        var best:Float=0,mode:Float=0
        for a in votes {
            var score:Float=0
            for b in votes {
                let r=(b.depth-a.depth)/0.058
                score+=b.weight*max(0,1-r*r)
            }
            score/=1+0.55*a.depth
            if score>best {best=score;mode=a.depth}
        }
        var sum:Float=0,total:Float=0
        var inliers=0
        for a in votes where abs(a.depth-mode)<0.055 {
            let r=(a.depth-mode)/0.028
            let w=a.weight/(1+r*r)
            sum+=w*a.depth;total+=w;inliers+=1
        }
        guard inliers>=3,total>0.40 else{return nil}
        let depth=sum/total
        let center=k.unproject(h.palm,depth)
        let ray=normalize(center)
        let unit=XYZ(transverse.x,transverse.y,0)
        let lateral=normalize(unit-dot(unit,ray)*ray)
        let windingSign:Float=transverse.x<0 ? -1:1
        var model=(offset(5)-offset(17))*direction/size
        // Only the rigid knuckle row supplies a transverse depth slope.
        // At the silhouette these samples can coincide, so rely on the
        // anatomical prior until the two sides are separately visible.
        var proximal:Float=0,distal:Float=0,wp:Float=0,wd:Float=0
        for v in votes where abs(v.depth-mode)<0.044 {
            let w=v.weight
            if v.joint==5 || v.joint==9 {
                proximal+=w*v.optical;wp+=w
            } else if v.joint==13 || v.joint==17 {
                distal+=w*v.optical;wd+=w
            }
        }
        if !edge && wp>0.55 && wd>0.55 {
            let diff=proximal/wp-distal/wd
            if abs(diff)<0.085 {
                let slope=1.5*diff*direction*k.fx/(depth*size)
                model=0.57*model+0.43*max(-1.1,min(1.1,slope))
            }
        }
        if turnSign==0 {turnSign = -side*windingSign}
        if abs(model)>0.14 {turnSign=model<0 ? -1:1}
        let amount=abs(model)/max(abs(width),0.07)
        let edgeFloor=max(0,1-abs(width)/0.48)
        let angle=turnSign*min(1.34,max(atan(amount),edgeFloor*1.30))
        let across=lateral*cos(angle)+ray*sin(angle)
        let up=normalize(cross(across,ray))
        var normal=normalize(cross(across,up))
        if dot(normal,ray)>0 {normal = -normal}
        guard dot(normal,ray)<0 else{return nil}
        return PalmFit(center:center,across:across.x<0 ? -across:across,up:up,normal:normal,
                       quality:min(0.60,0.13+total*0.026))
    }
}
