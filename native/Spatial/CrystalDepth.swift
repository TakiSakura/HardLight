import Foundation
import simd

// One optical range track per classifier identity. Scene depth is raw
// camera Z (metres), while tracked pixels and projected faces are mirrored.
private struct CrystalHandRange {
    private var whole=WholeHand()
    private var z:Float?
    private var stamp:Double = -10
    private var pending:Float?
    private var repeats=0
    private var breadth:Float?
    private var previous=[Int:Float]()
    private var offsets=[Int:Float]()
    private var lastMeasured=[Int:Double]()
    private var pitch:Float=0

    struct Support {
        let z,pitch:Float
        let tips:[Int:Float]
        var pinch:Float {((tips[4] ?? z)+(tips[8] ?? z))*0.5}
        var rim:[Float] {[4,12,20].map { tips[$0] ?? z }}
    }

    mutating func read(_ h:Hand,_ k:MetricK,_ depth:UnsafePointer<Float>,
                       _ q:UnsafePointer<UInt8>?,_ t:Double,_ held:Bool,_ fans:Bool)->Support? {
        guard h.p.count==21,h.z.count==21 else{return nil}
        let elapsed=t-stamp
        if elapsed>0.23 || elapsed<0 {self=CrystalHandRange()}
        let dt=Float(min(0.065,max(0.001,elapsed)))
        let fit=fitPalm(h,k,depth,q)
        let backup=whole.read(h,k,depth,q,h.palm.x<k.principal.x ? 1:-1)
        var surface=fit ?? backup
        if let prior=z,let a=fit,let b=backup,abs(a.center.z-b.center.z)>0.045,
           abs(b.center.z-prior)+0.022<abs(a.center.z-prior) {surface=b}
        guard let surface,surface.quality>0.12 else{return nil}
        let measured=surface.center.z
        let span=h.width*measured/k.fx
        // Reject a background wall substituted for a hand-sized patch.
        guard measured>0.16,measured<3.4,span>0.016,span<0.19 else{return nil}
        if let prior=z {
            let delta=measured-prior
            // A sudden jump toward the lens with no matching change in
            // apparent hand size usually means another surface crossed it.
            if held,let breadth,delta < -0.085,span<0.82*breadth {return nil}
            if abs(delta)>0.039+1.15*dt {
                if let pending,abs(pending-measured)<0.032 {repeats+=1}
                else {repeats=1}
                pending=measured
                // A nearby crossing hand should occlude a held solid. Its
                // depth must not immediately relocate that solid.
                let required=held && delta < -0.08 ? 8:3
                if repeats<required {return nil}
            }
            let rate:Float=23+48*smooth((abs(delta)-0.003)/0.034)
            let step=delta*(1-exp(-dt*rate))
            z=prior+max(-dt*1.65,min(dt*1.65,step))
        } else {z=measured}
        pending=nil;repeats=0
        let first=stamp<0
        stamp=t
        let center=z ?? measured
        let physicalWidth=h.width*center/k.fx
        let priorWidth=breadth ?? physicalWidth
        breadth=priorWidth+(physicalWidth-priorWidth)*(1-exp(-dt*5))
        // A rotation about the camera ray is already encoded by g.roll.
        // Only the axial tilt of the wrist-to-MCP direction is added here.
        let tilt:Float=fit == nil ? pitch:max(-0.46,min(0.46,dot(surface.up,normalize(surface.center))))
        pitch+=(tilt-pitch)*(first ? 1:1-exp(-dt*15))
        if held {return Support(z:center,pitch:pitch,tips:[:])}

        let mean=(h.z[0]+h.z[5]+h.z[9]+h.z[13]+h.z[17])*0.20
        var tips=[Int:Float]()
        for j in [4,8,12,20] {
            let dz=(h.z[j]-mean)*center/k.fx
            let model=center+(dz.isFinite ? min(0.13,max(-0.15,dz)):0)
            let point=h.p[j]
            var samples=[Float]()
            if point.x>=0,point.y>=0,point.x<1920,point.y<1440 {
                let x=255-Int(point.x/7.5),y=Int(point.y/7.5)
                for v in max(0,y-1)...min(191,y+1) {
                    for u in max(0,x-1)...min(255,x+1) {
                        let index=v*256+u
                        let d=depth[index]
                        if (q?[index] ?? 1)>0,d>0.16,d<3.4,abs(d-model)<0.060,abs(d-center)<0.17 {
                            samples.append(d)
                        }
                    }
                }
            }
            var value=model,observed=false
            if samples.count>=3 {
                samples.sort()
                let median=samples[samples.count/2]
                if samples.filter({abs($0-median)<0.018}).count>=3 {value=median;observed=true}
            }
            if fans {
                // Filter a fingertip relative to its moving palm. A missed
                // 3x3 depth patch should not flip the whole fan to model Z.
                if observed {lastMeasured[j]=t}
                var offset=value-center
                if let old=offsets[j] {
                    if !observed && t-(lastMeasured[j] ?? -1)<0.080 {offset=old}
                    let delta=offset-old
                    let rate:Float=10+52*smooth((abs(delta)-0.005)/0.026)
                    let step=delta*(1-exp(-dt*rate))
                    offset=old+min(dt*1.1,max(-dt*1.1,step))
                }
                offsets[j]=offset
                value=center+offset
            } else if let prior=previous[j] {
                let d=value-prior
                value=prior+max(-2.5*dt,min(2.5*dt,d*(1-exp(-dt*52))))
            }
            tips[j]=max(0.135,value)
        }
        previous=tips
        return Support(z:center,pitch:pitch,tips:tips)
    }
}

/// The eight-stage classifier owns topology, ordering, seal timing and
/// release. This adapter only assigns depth and projects the sealed solid.
struct CrystalDepth {
    static let foldRangeLifetime:Double=0.24
    private typealias ZFace=SIMD4<Float>
    private var lead=CrystalHandRange(),support=CrystalHandRange()
    private var lastValid:Double = -10,lastFrame:Double = -10
    private var cached=[ZFace](),cachedFaces=[Face]()
    private var seal=[ZFace]()
    private var radius:Float?
    private(set) var projected=[Face]()
    private var folding=false

    mutating func update(_ g:Gesture,_ k:MetricK,_ depth:UnsafePointer<Float>,
                         _ q:UnsafePointer<UInt8>?,_ t:Double)->[SIMD4<Float>] {
        if g.mode != .crystal || g.stage == .pinch || g.stage == .done || g.shapes.isEmpty {
            self=CrystalDepth()
            projected=g.shapes
            return []
        }
        if t<lastFrame || t-lastFrame>0.30 {self=CrystalDepth()}
        lastFrame=t
        projected=g.shapes
        folding=g.stage == .fold
        let fans=folding || g.stage == .weave
        let held=g.stage == .transfer || g.stage == .hold
        guard !g.lost,let h=g.visible.first,
              let l=lead.read(h,k,depth,q,t,held,fans) else{return coast(t,held)}
        var result=[ZFace]()
        if held {
            guard g.shapes.count==6,g.radius>0 else{return []}
            if radius==nil {
                radius=min(0.21,min(l.z*0.44,max(0.008,g.radius*l.z/k.fx)))
                // Freeze both depth fans once. During the transfer only
                // the leading hand may influence the moving solid.
                if cached.count==6 && t-lastValid<0.16 {seal=cached}
                else {seal=Array(repeating:ZFace(l.z,l.z,l.z,1),count:6)}
            }
            let phase=g.stage == .hold ? Float(1):smooth(Float(t-g.entered)/0.55)
            let full=radius ?? 0
            let shrink=g.stage == .hold ? clip(distance(g.shapes[0].ab.lowHalf,g.shapes[3].ab.lowHalf)/(2.3*g.radius)):1
            let size=min(full*shrink,l.z*0.52)
            // Keep the pickup pivot used by Gesture, but give the sealed
            // crystal a fixed size in metres as its owner approaches.
            let pivot=g.anchor+V(0,g.radius*1.32)
            let center=k.unproject(pivot,l.z)-XYZ(0,1.32*full,0)
            let ray=normalize(center)
            let v=XYZ(sin(g.roll),-cos(g.roll),0)
            let right=normalize(cross(ray,v))
            let up=normalize(cross(right,ray))
            let angle=asin(Float(0.32))+0.66*l.pitch
            let rimAxis=up*sin(angle)+ray*cos(angle)
            let pole=(up*cos(angle)-ray*sin(angle))*(size*1.15/sqrt(1-Float(0.32*0.32)))
            let spin=g.spin+2*g.roll
            let rim=(0..<3).map { i -> XYZ in
                let a=spin+Float(i)*2*Float.pi/3
                return center+size*(right*cos(a)+rimAxis*sin(a))
            }
            let pixels=rim.map{k.project($0)}
            let solid=fan(k.project(center+pole),pixels)+fan(k.project(center-pole),pixels)
            projected=phase<1 && g.seal.count==6 ? blend(g.seal,solid,phase):solid
            for i in 0..<6 {
                let apex=i<3 ? center.z+pole.z:center.z-pole.z
                let face=ZFace(apex,rim[i%3].z,rim[(i+1)%3].z,1)
                result.append(seal[i]+(face-seal[i])*phase)
            }
        } else {
            radius=nil
            seal.removeAll(keepingCapacity:true)
            guard g.visible.count>=2,let r=support.read(g.visible[1],k,depth,q,t,false,fans) else{return coast(t,false)}
            // A stage can advance in the very frame that emitted the
            // previous shape. Use actual face topology for that frame.
            if g.shapes.count==1 {
                result=g.shapes[0].info.z>0.5
                    ? [ZFace(l.pinch,r.tips[4] ?? r.z,r.tips[8] ?? r.z,1)]
                    : [ZFace(l.pinch,r.pinch,r.pinch,1)]
            } else if g.shapes.count==6 {
                let a=l.rim,b=r.rim
                let common=(a.reduce(0,+)+b.reduce(0,+))/6
                for ring in [a,b] {
                    for i in 0..<3 {result.append(ZFace(common,ring[i],ring[(i+1)%3],1))}
                }
            }
        }
        guard result.count==projected.count,
              result.allSatisfy({min($0.x,$0.y,$0.z)>0.09 && max($0.x,$0.y,$0.z)<4 &&
                  $0.x.isFinite && $0.y.isFinite && $0.z.isFinite}) else {
            projected=g.shapes
            return []
        }
        cached=result;cachedFaces=projected;lastValid=t
        return result
    }

    private mutating func coast(_ t:Double,_ held:Bool)->[ZFace] {
        let age=t-lastValid
        if folding && projected.count==6 {
            // Never fall back to six unmasked facets in the middle of
            // Fold. Retain the last range briefly, then fade on depth loss.
            guard cached.count==6,age<Self.foldRangeLifetime else {projected=[];return []}
            let weight=1-smooth(Float((age-0.09)/0.15))
            for i in projected.indices {projected[i].info.w*=weight}
            return cached
        }
        guard age<0.115,cached.count==projected.count else{return []}
        if held {projected=cachedFaces}
        else if cachedFaces.first?.info.z != projected.first?.info.z {return []}
        return cached
    }
}
