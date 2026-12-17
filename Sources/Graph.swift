import AppKit

let accent = NSColor(name:nil) { appearance in
    if appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua {
        return NSColor(srgbRed:0.24, green:0.83, blue:0.76, alpha:1)
    }
    return NSColor(srgbRed:0, green:0.46, blue:0.46, alpha:1)
}

final class Graph: NSView {
    weak var panel: Panel?
    var rpmStep = 50.0
    var curve = FanConfig()
    var limit = 5779.0
    var live: Double?
    var target: Double?
    var selected = 0
    var changed: () -> Void = {}
    var dragging = false
    var willEdit: () -> Void = {}
    var reference: FanConfig?
    var hoverPoint: NSPoint?
    private var tracking: NSTrackingArea?
    private var moved = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let item = NSTrackingArea(rect:bounds,options:[.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self)
        addTrackingArea(item)
        tracking = item
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow,from:nil)
        hoverPoint = area.contains(point) ? point : nil
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        needsDisplay = true
    }
    override func resetCursorRects() { addCursorRect(area,cursor:.crosshair) }

    var area: NSRect { bounds.insetBy(dx: 16, dy: 0).divided(atDistance: 39, from: .minXEdge).remainder.insetBy(dx: 0, dy: 23) }
    var ceilingRPM: Double { ceil(limit / 1000) * 1000 }
    func x(_ t: Double) -> Double { area.minX + (t - 30) * area.width / 65 }
    func y(_ rpm: Double) -> Double { area.minY + min(1, rpm / ceilingRPM) * area.height }
    func location(_ point: CurvePoint) -> NSPoint { NSPoint(x: x(point.temp), y: y(point.rpm)) }
    func degrees(_ p: NSPoint) -> Double { 30 + 65 * (p.x - area.minX) / area.width }

    override func draw(_ dirty: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        guard let first = curve.points.first, let last = curve.points.last else { return }
        func line(_ a: NSPoint, _ b: NSPoint, _ color: NSColor, dashed: Bool = false) {
            let path = NSBezierPath()
            path.move(to: a)
            path.line(to: b)
            if dashed { path.setLineDash([4, 4], count: 2, phase: 0) }
            color.setStroke()
            path.stroke()
        }
        func label(_ text: String, _ x: Double, _ y: Double, align: Double = 0.5) {
            let str = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor])
            str.draw(at: NSPoint(x: x - align * str.size().width, y: y - str.size().height / 2))
        }
        for t in stride(from: 30.0, through: 90, by: 10) {
            line(NSPoint(x: x(t),y: area.minY), NSPoint(x: x(t), y: area.maxY), .separatorColor.withAlphaComponent(0.13))
            label("\(Int(t))°", x(t), 10)
        }
        for r in stride(from: 0.0, through: ceilingRPM, by: 1500) {
            line(NSPoint(x: area.minX,y: y(r)), NSPoint(x: area.maxX,y: y(r)), .separatorColor)
            label("\(Int(r))", area.minX - 10, y(r), align: 1)
        }
        if let reference, let start = reference.points.first, let end = reference.points.last {
            let original = NSBezierPath()
            original.move(to:NSPoint(x:area.minX,y:y(start.rpm)))
            for point in reference.points { original.line(to:location(point)) }
            original.line(to:NSPoint(x:area.maxX,y:y(end.rpm)))
            original.setLineDash([5,4],count:2,phase:0)
            original.lineWidth = 1.8
            NSColor.secondaryLabelColor.setStroke()
            original.stroke()
        }
        let stroke = NSBezierPath()
        stroke.move(to: NSPoint(x: area.minX, y: y(first.rpm)))
        for point in curve.points { stroke.line(to: location(point)) }
        stroke.line(to: NSPoint(x: area.maxX, y: y(last.rpm)))
        let fill = stroke.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: area.maxX, y: area.minY))
        fill.line(to: area.origin)
        fill.close()
        NSGradient(starting: accent.withAlphaComponent(0.22), ending: accent.withAlphaComponent(0.015))?.draw(in: fill, angle: -90)
        accent.setStroke()
        stroke.lineWidth = 2.5
        stroke.lineJoinStyle = .round
        stroke.stroke()
        func dot(_ p: NSPoint, _ r: Double, _ color: NSColor) {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x-r,y: p.y-r,width: 2*r,height: 2*r)).fill()
        }
        for (i, point) in curve.points.enumerated() {
            let pos = location(point)
            if i == selected { dot(pos,10,accent.withAlphaComponent(0.18)) }
            dot(pos,i == selected ? 6 : 4.7,accent)
            dot(pos,i == selected ? 3.2 : 2.7,.controlBackgroundColor)
        }
        if let live, let target {
            let pos = NSPoint(x: x(min(95, max(30,live))), y: y(target))
            line(NSPoint(x: pos.x,y: area.minY), NSPoint(x: pos.x, y: area.maxY), .systemOrange,dashed: true)
            dot(pos,6.5,.controlBackgroundColor)
            dot(pos,4.5,.systemOrange)
        }
        if let t = dragging ? curve.points[selected].temp : hoverPoint.map({ degrees($0).rounded() }) {
            let rpm = curve.rpm(at:t)
            let pos = NSPoint(x:x(t),y:y(rpm))
            let readout = NSAttributedString(string:String(format:"%.0f °C   %.0f RPM",t,rpm),
                attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:12,weight:.semibold),.foregroundColor:NSColor.textBackgroundColor])
            let width = readout.size().width + 18
            let box = NSRect(x:min(area.maxX-width,max(area.minX,pos.x-width/2)),
                             y:pos.y > area.maxY-40 ? pos.y-40 : pos.y+13,width:width,height:26)
            NSColor.labelColor.setFill()
            NSBezierPath(roundedRect:box,xRadius:7,yRadius:7).fill()
            readout.draw(at:NSPoint(x:box.minX+9,y:box.minY+5))
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        var inserted = curve
        if let i = pointIndex(at:p) {
            selected = i
            dragging = true
            moved = false
        } else if event.clickCount == 2, area.insetBy(dx: -4,dy: -4).contains(p),
                  let i = inserted.insert(at: degrees(p), limit: limit) {
            willEdit()
            curve = inserted
            selected = i
        } else { return }
        changed()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        if !moved { willEdit(); moved = true }
        let p = convert(event.locationInWindow, from: nil)
        let rpm = ((p.y-area.minY) * ceilingRPM / area.height / rpmStep).rounded() * rpmStep
        curve.move(selected, to: degrees(p), rpm: rpm, limit: limit)
        changed()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { dragging = false; hoverPoint = nil; needsDisplay = true }
}
