import AppKit

// Camera-relative plan view. +Z points away from the lens, up in AppKit.
// Hold only the current frame's cubic controls or torso and trail samples.
final class DepthInset: NSView {
    private var points = [SIMD3<Float>]()
    private var held = false
    private var state = ""
    private var guide=[XYZ]()
    private var progress:Float=0
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ points: [SIMD3<Float>], _ status: String,_ guide:[XYZ]=[],_ progress:Float=0) {
        self.progress=progress
        self.guide=guide
        state=status
        let held=status != ""
        if status=="off" { self.points=[];isHidden=true;return }
        guard points.count == 4 || points.count >= 6, points.allSatisfy({$0.x.isFinite && $0.y.isFinite && $0.z.isFinite}) else {
            self.points.removeAll()
            isHidden = false
            needsDisplay = true
            return
        }
        self.points = points
        self.held = held
        isHidden = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        g.saveGState()
        defer { g.restoreGState() }
        let s = min(bounds.width/248, bounds.height/136)
        g.translateBy(x: bounds.midX-124*s, y: bounds.midY-68*s)
        g.scaleBy(x:s, y:s)
        let bright = NSColor.white.withAlphaComponent(0.96)
        let muted = NSColor.white.withAlphaComponent(0.68)
        let cyan = NSColor(srgbRed:0.34, green:0.9, blue:1, alpha:1)
        let pink = NSColor(srgbRed:1, green:0.56, blue:0.83, alpha:1)
        let violet = NSColor(srgbRed:0.81, green:0.72, blue:1, alpha:1)
        let card = NSBezierPath(roundedRect:NSRect(x:1,y:1,width:246,height:134), xRadius:15, yRadius:15)
        NSColor(srgbRed:0.034, green:0.044, blue:0.093, alpha:0.89).setFill()
        card.fill()
        NSColor.white.withAlphaComponent(0.21).setStroke()
        card.lineWidth=1
        card.stroke()

        func label(_ text:String, _ x:CGFloat, _ y:CGFloat, _ font:NSFont, _ color:NSColor) {
            (text as NSString).draw(at:NSPoint(x:x,y:y),withAttributes:[.font:font,.foregroundColor:color])
        }
        func line(_ a:CGPoint,_ b:CGPoint,_ color:NSColor,_ dash:[CGFloat] = []) {
            g.saveGState()
            g.setLineWidth(1)
            g.setStrokeColor(color.cgColor)
            g.setLineDash(phase:0, lengths:dash)
            g.move(to:a);g.addLine(to:b);g.strokePath()
            g.restoreGState()
        }
        func dot(_ center:CGPoint,_ r:CGFloat,_ color:NSColor) {
            g.setFillColor(color.cgColor)
            g.fillEllipse(in:CGRect(x:center.x-r,y:center.y-r,width:r*2,height:r*2))
        }

        let trail=points.count>=6
        if !trail && points.count != 4 {
            label("Top",14,109,.systemFont(ofSize:12,weight:.semibold),bright)
            label("D  Hide",199,110,.systemFont(ofSize:10,weight:.medium),muted)
            label("Waiting for both hands",49,64,.systemFont(ofSize:13,weight:.medium),violet)
            label("Show both open palms",60,40,.systemFont(ofSize:11),muted)
            return
        }
        let p=points
        label("Top",14,109,.systemFont(ofSize:12,weight:.semibold),bright)
        let holding=trail ? state=="Hold":held
        if trail {
            // Report only the exposed track's Z extent, never the gap
            // between the user and the snow or the width of the torso.
            let depths=p.dropFirst(3).map{Double($0.z)}
            let cm=100*(depths.max()!-depths.min()!)
            label(String(format:"Depth %.1f cm",cm),47,110,
                  .monospacedDigitSystemFont(ofSize:11,weight:.semibold),holding ? muted:violet)
            label(String(format:"%.0f%%",progress*100),153,110,.monospacedDigitSystemFont(ofSize:11,weight:.semibold),cyan)
        } else {
            let bow = 37.5 * Double(p[0].z+p[3].z-p[1].z-p[2].z)
            label(String(format:"%+.1f cm",abs(bow)<0.05 ? 0.0:bow),50,110,
                  .monospacedDigitSystemFont(ofSize:12,weight:.semibold),held ? muted:violet)
            if held { label(state,137,109,.systemFont(ofSize:10),muted) }
        }
        label("D  Hide",199,110,.systemFont(ofSize:10,weight:.medium),muted)
        let grid=NSColor.white.withAlphaComponent(0.09)
        for x in stride(from:CGFloat(24),through:224,by:25) {
            line(CGPoint(x:x,y:25),CGPoint(x:x,y:101),grid)
        }
        for y in stride(from:CGFloat(29),through:101,by:18) {
            line(CGPoint(x:14,y:y),CGPoint(x:234,y:y),grid)
        }
        // Fit the entire locked guide once, including the unrevealed arc.
        // Pulling changes only the highlighted length, never the viewport.
        let bounds=guide.isEmpty ? p:Array(p.prefix(3))+guide
        let xs=bounds.map{CGFloat($0.x)}, zs=bounds.map{CGFloat($0.z)}
        let x0=xs.min()!, x1=xs.max()!, z0=zs.min()!, z1=zs.max()!
        let scale=min(420,210/max(0.001,x1-x0),66/max(0.001,z1-z0))
        func project(_ point:XYZ)->CGPoint {
            CGPoint(x:124+(CGFloat(point.x)-(x0+x1)/2)*scale,
                    y:65+(CGFloat(point.z)-(z0+z1)/2)*scale)
        }
        let q=p.map(project)
        g.setLineCap(.round)
        let arc=CGMutablePath()
        if trail {
            if let first=guide.first {
                g.saveGState()
                g.setLineDash(phase:0,lengths:[2,3])
                g.setStrokeColor(cyan.withAlphaComponent(0.48).cgColor)
                g.setLineWidth(1.2)
                g.move(to:project(first))
                for point in guide.dropFirst() {g.addLine(to:project(point))}
                g.strokePath()
                g.restoreGState()
            }
            // Draw the initial shoulder axis and a subdued front outline
            // through the chest sample, behind the independently sampled arc.
            let l=q[0],c=q[1],r=q[2]
            let torso=CGMutablePath()
            let dx=(r.x-l.x)*0.23,dy=(r.y-l.y)*0.23
            torso.move(to:l)
            torso.addQuadCurve(to:c,control:CGPoint(x:c.x-dx,y:c.y-dy))
            torso.addQuadCurve(to:r,control:CGPoint(x:c.x+dx,y:c.y+dy))
            g.addPath(torso)
            g.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
            g.fillPath()
            line(l,r,NSColor.white.withAlphaComponent(0.36),[3,3])
            g.addPath(torso)
            g.setStrokeColor(muted.cgColor)
            g.setLineWidth(1.3)
            g.strokePath()
            dot(l,2.2,muted);dot(c,2.4,bright);dot(r,2.2,muted)
            // Do not fit another Bézier. The samples already follow the
            // live curve and may travel in either direction around the torso.
            arc.move(to:q[3])
            for point in q.dropFirst(4) {arc.addLine(to:point)}
            g.setLineJoin(.round)
        } else {
            line(q[0],q[3],NSColor.white.withAlphaComponent(0.22),[1,4])
            line(q[0],q[1],cyan.withAlphaComponent(0.68),[3,3])
            line(q[3],q[2],pink.withAlphaComponent(0.68),[3,3])
            dot(q[1],2,cyan.withAlphaComponent(0.72))
            dot(q[2],2,pink.withAlphaComponent(0.72))
            arc.move(to:q[0])
            arc.addCurve(to:q[3],control1:q[1],control2:q[2])
        }
        g.addPath(arc)
        g.setStrokeColor(violet.withAlphaComponent(0.18).cgColor)
        g.setLineWidth(6)
        g.strokePath()
        g.addPath(arc)
        g.setStrokeColor((holding ? muted:violet).cgColor)
        g.setLineWidth(2.3)
        g.strokePath()
        for (i,color) in [(trail ? 3:0,cyan),(q.count-1,pink)] {
            dot(q[i],6,color.withAlphaComponent(0.21))
            dot(q[i],3.9,color)
            dot(q[i],1.6,bright)
        }
        // The camera marks viewing direction only, not its distance.
        line(CGPoint(x:15,y:14),CGPoint(x:92,y:14),grid)
        line(CGPoint(x:156,y:14),CGPoint(x:233,y:14),grid)
        label("↑  Lens",106,7,.systemFont(ofSize:10,weight:.medium),muted)
    }
}
