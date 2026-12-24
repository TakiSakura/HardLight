import Foundation
import simd

// Motion history lives on the surface the camera can see. Only the output
// pose is displaced, so hidden-side guesses never become depth observations.
struct PalmOrigin {
    var thickness:Float=0.027
    var weight:Float=0
    private var direction:XYZ?
    private var last:Double = -10
    mutating func estimate(_ fit:PalmFit,_ hand:Hand?,_ k:MetricK,_ t:Double,
                           _ dorsal:Bool,_ edge:Bool,_ predicted:Bool)->PalmFit {
        let dt=Float(max(0.001,min(0.05,t-last)))
        let reset=t-last>0.38
        last=t
        if reset {direction=nil;thickness=0.027}
        let ray=normalize(fit.center)
        // The visible plane normal points toward the lens on both surfaces.
        // Use the anatomical sign before shifting or constructing a handle.
        var visible=fit.normal
        if dot(visible,ray)>0 {visible = -visible}
        let n=dorsal ? -visible:visible
        if let h=hand,!edge,!predicted,h.closed<=1,abs(dot(visible,ray))>0.66 {
            // Distance between index and little MCP on the observed plane.
            func hit(_ pixel:V)->XYZ {
                let r=k.unproject(pixel,1)
                let den=dot(r,visible)
                if abs(den)<0.22 {return fit.center}
                return r*(dot(fit.center,visible)/den)
            }
            let w=distance(hit(h.p[5]),hit(h.p[17]))
            if w>0.036,w<0.114 {
                let target=min(0.036,max(0.019,w*0.395))
                thickness+=(target-thickness)*(1-exp(-dt*3))
            }
        }
        let target:Float=dorsal ? 1:0
        if reset {weight=target}
        else if !predicted && !edge {weight+=(target-weight)*(1-exp(-dt*27))}
        if weight<0.003 {weight=0}
        if weight>0.997 {weight=1}
        if let previous=direction {
            if !edge && !predicted {
                if dot(previous,n) < -0.55 {direction=n}
                else {direction=normalize(previous+(n-previous)*(1-exp(-dt*28)))}
            }
        } else {direction=n}
        // Taper the shift on edge views. For a fully exposed dorsum move
        // one estimated thickness along the hidden palm's outward normal.
        let facing=direction ?? n
        let shift = (dorsal ? facing : -visible)*(weight*thickness)
        let origin=fit.center+shift
        return PalmFit(center:origin,across:fit.across,up:fit.up,normal:facing,quality:fit.quality)
    }
}
