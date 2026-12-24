import Foundation
import simd

// At grazing incidence, the depth sensor sees the narrow leading edge
// of the hand. Its surface normal and depth are not those of the palm.
struct EdgePalm {
    private var last:Double = -10
    private var width:Float?
    private var previous:XYZ?
    private var lateralSign:Float=0
    private var newSide=0
    private var awayTime:Float=0
    private var facingGap=false
    var inwardWeight:Float {facingGap ? strength:0}
    private(set) var overridden=false
    private var anchorDelta=XYZ.zero
    private var priorUp:XYZ?
    var strength:Float=0
    var rimSupported=false

    mutating func correct(_ base:PalmContact,_ raw:PalmFit,_ hand:Hand?,_ k:MetricK,
                          _ depth:UnsafePointer<Float>,_ confidence:UnsafePointer<UInt8>?,
                          _ side:Float,_ thickness:Float,_ t:Double,_ predicted:Bool,
                          gap:V?=nil,direct:Bool=false,back:Bool=false)->PalmContact {
        if t-last>0.32 {self=EdgePalm()}
        let dt=Float(max(0.002,min(0.05,t-last)));last=t
        rimSupported=false;overridden=false
        func unit(_ x:XYZ,_ fallback:XYZ)->XYZ {
            let d=length(x)
            return d.isFinite && d>0.00001 ? x/d:fallback
        }
        guard let hand,!predicted,hand.p.count==21,hand.z.count==21 else {
            if strength>0.1,let n=previous,let up=priorUp {
                return PalmContact(point:raw.center+anchorDelta,normal:n,up:up,radius:base.radius)
            }
            return base
        }
        let p=hand.p
        let mcp=avg([p[5],p[9],p[13],p[17]])
        let along=mcp-p[0],size=length(along)
        guard size>20,size<1200 else{return base}
        let uv=p[0]+0.565*along
        let z=raw.center.z
        let ray=normalize(k.unproject(uv,1))
        let transverse=V(-along.y,along.x)/size
        let projected=dot(p[5]-p[17],transverse)*side
        let ratio=abs(projected)/size
        let wide=abs(dot(raw.normal,ray))
        let zMean=(hand.z[5]+hand.z[9]+hand.z[13]+hand.z[17])*0.25
        func joint(_ i:Int)->XYZ {
            let dz=(hand.z[i]-zMean)*z/k.fx
            return k.unproject(p[i],z+(dz.isFinite ? max(-0.11,min(0.11,dz)):0))
        }
        let axis=(joint(5)+joint(9)+joint(13)+joint(17))*0.25-joint(0)
        let u=unit(axis,base.up)
        let radial=unit(ray-u*dot(u,ray),ray)
        let transverse3=unit(cross(radial,u),XYZ(transverse.x,transverse.y,0))
        let knuckle=(joint(5)-joint(17))*side
        let across=knuckle-dot(knuckle,u)*u
        let implied=length(across)
        let expected=max(0.044,min(0.094,length(axis)*0.76))
        if ratio>0.55,wide>0.64,implied>0.037,implied<0.114 {
            let old=width ?? implied
            width=old+(implied-old)*(1-exp(-dt*4))
        }
        let breadth=width ?? (implied>0.65*expected && implied<1.4*expected ? implied:expected)
        // Foreshortening is relative to the *local* ray. A hand whose
        // plane is perpendicular to the screen can still show its face
        // near the edge of the image.
        let signedWidth=dot(across,transverse3)
        let fraction=max(-1,min(1,signedWidth/breadth))
        let slim=min(abs(fraction),ratio/0.76)
        let depthOrder=dot(across,radial)
        let hint=dot(previous ?? base.normal,transverse3)
        let sign:Float=abs(depthOrder)>breadth*0.18 ? (depthOrder>0 ? 1:-1) :
            abs(hint)>0.18 ? (hint>0 ? 1:-1) : side
        // At the silhouette the order of estimated knuckle Z values is
        // ambiguous. For two upright hands choose the lateral solution
        // toward the other palm. Preserve a deliberate outward turn only
        // if a real palm plane and the thumb agreed before overlap.
        let toward=gap.map { length($0)>1 ? normalize($0):V(side,0) } ?? V(side,0)
        let alignment=dot(transverse,toward)
        let inward:Float=alignment>=0 ? 1:-1
        let thumbOrder=dot((joint(2)-joint(17))*side,radial)*inward
        let plane=back ? -raw.normal:raw.normal
        let projectedTurn=dot(plane,transverse3)*inward
        let upright=transverse.x>0.48 && abs(alignment)>0.48
        if slim>0.44 {
            let turningAway=direct && raw.quality>0.36 && projectedTurn < -0.46
                && depthOrder*inward < -0.28*breadth && thumbOrder < -0.28*breadth
            awayTime=max(0,min(0.16,awayTime+(turningAway ? dt : -dt*1.6)))
        }
        if !upright || slim>0.86 {awayTime=0}
        let entering=slim<(facingGap ? 0.80:0.69)
        facingGap=upright && entering && awayTime<0.060
        if lateralSign==0 {lateralSign=sign}
        if facingGap {
            overridden=sign != inward
            lateralSign=inward;newSide=0
        } else if sign != lateralSign && abs(depthOrder)>breadth*0.40 {
            newSide+=1
            if newSide>=5 {lateralSign=sign;newSide=0}
        } else {newSide=0}
        let cosine=max(-0.995,min(0.995,fraction))
        let sine=sqrt(max(0,1-cosine*cosine))*lateralSign
        let anatomical=unit(transverse3*sine-radial*cosine,base.normal)
        // At the image edges the camera still sees part of a screen-
        // perpendicular palm. Only allow this extra path when there is
        // independent knuckle Z support for the turn.
        let depthEvidence=smooth((abs(depthOrder)/breadth-0.30)/0.41)
        let screenEdge=1-smooth((abs(anatomical.z)-0.30)/0.32)
        let narrow=1-smooth((slim-0.40)/0.39)
        let paired=facingGap ? 1-smooth((slim-0.50)/0.27):0
        let goal=max(paired,narrow,screenEdge*depthEvidence)
        strength=previous==nil ? goal:strength+(goal-strength)*(1-exp(-dt*40))
        if strength<0.005 {strength=0}
        if strength>0.995 {strength=1}
        if strength==0 {
            previous=base.normal;priorUp=base.up;anchorDelta=base.point-raw.center
            lateralSign=0;newSide=0
            return base
        }
        var n=unit(base.normal*(1-strength)+anatomical*strength,anatomical)
        if let old=previous,dot(old,n)>0 {
            n=unit(old+(n-old)*(1-exp(-dt*46)),n)
        }
        let arm=base.up*(1-strength)+u*strength
        let up=unit(arm-dot(arm,n)*n,unit(cross(n,transverse3),base.up))
        // Read the front rim directly from a wrist-to-MCP strip. The
        // whole-hand fallback already corrects joint depths, so never
        // add half a breadth to its corrected centre when this is absent.
        var samples=[Float]()
        let radius=max(1,min(10,Int(abs(projected)*0.44/7.5)))
        for i in 0..<7 {
            let pixel=p[0]+along*(0.29+Float(i)*0.082)
            guard pixel.x>9,pixel.x<1910,pixel.y>9,pixel.y<1430 else{continue}
            let x=255-Int(pixel.x/7.5),y=Int(pixel.y/7.5)
            for j in -radius...radius {
                let u=x-Int(round(Float(j)*transverse.x)),v=y+Int(round(Float(j)*transverse.y))
                guard u>=0,u<256,v>=0,v<192 else {continue}
                let index=v*256+u
                let d=depth[index]
                if (confidence?[index] ?? 1)>0,d>0.16,d<3.8,abs(d-z)<0.085 {samples.append(d)}
            }
        }
        var centerZ=z
        if samples.count>=5 {
            samples.sort()
            let rim=samples[samples.count/2]
            let front=samples[samples.count/8]
            // Distance to the visible side or broad face along the
            // actual viewing ray. Never divide by a vanishing cosine.
            let acrossDir=transverse3*cosine+radial*sine
            let toEdge=0.5*breadth/max(0.05,abs(dot(acrossDir,ray)))
            let toFace=0.5*thickness/max(0.05,abs(dot(anatomical,ray)))
            let collinear=abs(dot(u,ray))
            if collinear<0.86 && samples[3*samples.count/4]-samples[samples.count/4]<0.048 {
                // A flat, foreshortened patch often contains only front
                // rim returns. For a resolved slope use the centre ray.
                let flat=1-smooth((rim-front-0.003)/0.011)
                let extent=0.5*(breadth*abs(acrossDir.z)+thickness*abs(anatomical.z))
                let centerRay=rim+min(0.047,min(toEdge,toFace)*ray.z)
                centerZ=centerRay+(rim+extent-centerRay)*flat
                rimSupported=true
            }
        }
        let target=k.unproject(uv,centerZ)+n*(0.5*thickness+0.002)
        let position=base.point+(target-base.point)*strength
        let offset=position-raw.center
        let step=min(1,1.65*dt/max(0.00001,distance(offset,anchorDelta)))
        anchorDelta=previous==nil ? offset:anchorDelta+(offset-anchorDelta)*step
        previous=n;priorUp=up
        return PalmContact(point:raw.center+anchorDelta,normal:n,up:up,radius:base.radius)
    }
}
