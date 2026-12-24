import Foundation
import simd

// Translation is measured between two real camera frames. A rendering
// timestamp prediction would overshoot the video backdrop on reversals.
struct MotionCue {
    var transport=XYZ.zero
    var correction=XYZ.zero
    var drive:Float=0
    var steady:Float=0
    var depthDrive:Float=0
}

struct PalmMotion {
    private var points=[V]()
    private var last:Double = -10
    private var lastZ:Float=0
    private var velocity=V.zero
    private var priorVelocity=V.zero
    private var dz:Float=0
    private var drive:Float=0

    mutating func read(_ h:Hand?,_ pose:PalmContact,_ pixel:V?,_ side:Float,
                       _ k:MetricK,_ t:Double,_ predicted:Bool,cards:Bool=false)->MotionCue? {
        guard let h,!predicted,h.p.count>=18 else {self=PalmMotion();return nil}
        let current=[h.p[0],h.p[5],h.p[9],h.p[13],h.p[17]]
        let gap=t-last
        let z=pose.point.z
        if gap>0.050 || gap<0.004 {self=PalmMotion()}
        defer {last=t;points=current;lastZ=z}
        guard points.count==5 else {return nil}
        let dt=Float(gap)
        let span=max(40,h.width)
        func mid(_ p:[V])->V {p[0]+((p[1]+p[2]+p[3]+p[4])*0.25-p[0])*0.565}
        let center=mid(current)
        let delta=center-mid(points)
        let steps=zip(current,points).map{$0-$1}
        // Confidence requires the wrist and knuckles to travel together.
        // A single displaced landmark or a turning hand gets lower weight.
        let spread=steps.map{length($0-delta)}.sorted()[3]
        let magnitude=length(delta)
        let scale=dt*60*span
        let speed=magnitude/scale
        let coherent=1-smooth((spread/(0.04*span+magnitude)-0.24)/0.68)
        let continuity=dot(delta,velocity)/max(0.01,magnitude*length(velocity))
        let jump=smooth((speed-0.67)/0.54)
        // High frame rates amplify single-pixel noise in the velocity.
        // Require a measurable displacement before carrying a card fan.
        let floor=min(3.5,span*0.035)
        let reliable=coherent*(1-jump)*(cards ? smooth((magnitude-floor)/floor):1)
        let demand=smooth((speed-0.025)/0.105)*reliable
        let previousDrive=drive
        drive=max(demand,drive*exp(-dt*27))
        let turn=continuity < -0.25
        let currentVelocity=delta/dt
        // Keep the high-frequency error of an individual detection out
        // of the transported displacement during a sustained sweep.
        let speedChange=length(delta-velocity*dt)/max(1,magnitude)
        let tolerance:Float=cards ? 0.18:0.12
        let steady=previousDrive*demand*(1-smooth((speedChange-tolerance)/0.48))
        let carry=cards ? (priorVelocity+velocity)*0.5*dt:velocity*dt
        let velocityRate=61-(cards ? 17:44)*steady
        let reset=turn || previousDrive<0.35
        priorVelocity=reset ? currentVelocity:velocity
        velocity=reset ? currentVelocity:mix(velocity,currentVelocity,1-exp(-dt*velocityRate))
        var cue=MotionCue()
        cue.drive=drive
        let focal=V(k.fx,k.fy)
        // Cancel only the lag of the upstream pixel smoother. The back-
        // side, palm thickness, and edge-specific offsets stay intact.
        var gapUV=(center-(pixel ?? center))*(1-side)
        gapUV*=min(1,0.16*span/max(0.001,length(gapUV)))
        cue.correction=XYZ(gapUV/focal,0)*drive
        // Move the reference of the spring with a coherent palm. No
        // extrapolation beyond the latest camera sample, even at speed.
        let confidence:Float=cards ? 1:(turn ? 0.45:0.42+0.58*previousDrive)
        let shift=mix(delta*(0.71*demand*confidence),carry,steady)
        cue.transport=XYZ(shift/focal,0)
        cue.steady=steady
        let change=(z-lastZ)/dt
        if dz*change>0 {
            cue.depthDrive=smooth((min(abs(dz),abs(change))-0.13)/0.62)
        }
        dz=change
        return cue
    }
}
