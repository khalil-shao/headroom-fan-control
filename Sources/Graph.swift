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
    var fans: [Fan] = []
    var primary: Fan? { fans.first }
    var limit: Double { primary?.max ?? 100 }

    func rpm(_ point: CurvePoint) -> Double {
        guard let percent = point.percent else { return 0 }
        return primary?.rpm(at: percent) ?? percent
    }

    func readout(_ percent: Double?) -> String {
        guard let percent else { return tr("系统自动") }
        let speeds = fans.map { String(format: "%.0f", $0.rpm(at: percent)) }
        let amount = String(format: "%.2f%%", percent)
        return speeds.isEmpty ? amount : amount + "   " + speeds.joined(separator: " / ") + " RPM"
    }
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
    var ceilingRPM: Double { primary == nil ? 100 : ceil(limit / 1000) * 1000 }
    func x(_ t: Double) -> Double { area.minX + (t - 30) * area.width / 65 }
    func y(_ rpm: Double) -> Double { area.minY + min(1, rpm / ceilingRPM) * area.height }
    func location(_ point: CurvePoint) -> NSPoint { NSPoint(x: x(point.temp), y: y(rpm(point))) }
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
        for r in stride(from: 0.0, through: ceilingRPM, by: ceilingRPM / 4) {
            line(NSPoint(x: area.minX,y: y(r)), NSPoint(x: area.maxX,y: y(r)), .separatorColor)
            label("\(Int(r))", area.minX - 10, y(r), align: 1)
        }
        func plot(_ points: [CurvePoint], on path: NSBezierPath) {
            var automatic = points.first?.percent == nil
            for point in points {
                if automatic && point.percent != nil {
                    path.line(to: NSPoint(x: x(point.temp), y: y(0)))
                }
                path.line(to: location(point))
                automatic = point.percent == nil
            }
        }
        if let reference, let start = reference.points.first, let end = reference.points.last {
            let original = NSBezierPath()
            original.move(to:NSPoint(x:area.minX,y:y(rpm(start))))
            plot(reference.points, on: original)
            original.line(to:NSPoint(x:area.maxX,y:y(rpm(end))))
            original.setLineDash([5,4],count:2,phase:0)
            original.lineWidth = 1.8
            NSColor.secondaryLabelColor.setStroke()
            original.stroke()
        }
        let stroke = NSBezierPath()
        stroke.move(to: NSPoint(x: area.minX, y: y(rpm(first))))
        plot(curve.points, on: stroke)
        stroke.line(to: NSPoint(x: area.maxX, y: y(rpm(last))))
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
            let point = CurvePoint(temp: t, percent: curve.percent(at: t))
            let pos = location(point)
            let text = NSAttributedString(
                string: String(format: "%.0f °C   %@", t, readout(point.percent)),
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                             .foregroundColor: NSColor.labelColor.withAlphaComponent(0.88)]
            )
            let box = readoutFrame(at: pos, width: text.size().width + 18)
            let background = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
            NSColor.windowBackgroundColor.withAlphaComponent(0.76).setFill()
            background.fill()
            NSColor.separatorColor.setStroke()
            background.lineWidth = 0.5
            background.stroke()
            text.draw(at: NSPoint(x: box.minX + 9, y: box.midY - text.size().height / 2))
        }
    }

    private func readoutFrame(at point: NSPoint, width: CGFloat) -> NSRect {
        let height = 26.0
        let gap = 12.0
        // The curve is monotone, so its edges bound the entire span behind the label.
        func curveY(_ x: CGFloat) -> CGFloat {
            let temp = degrees(NSPoint(x: x, y: 0))
            return y(rpm(CurvePoint(temp: temp, percent: curve.percent(at: temp))))
        }
        let left = max(area.minX, min(point.x - width / 2, area.maxX - width))
        var low = curveY(left)
        var high = curveY(left + width)
        if let live, let target, (left - gap...left + width + gap).contains(x(live)) {
            low = min(low, y(target))
            high = max(high, y(target))
        }
        let above = high + gap
        let below = low - gap - height
        if above + height <= area.maxY {
            return NSRect(x: left, y: above, width: width, height: height)
        }
        if below >= area.minY {
            return NSRect(x: left, y: below, width: width, height: height)
        }
        // A steep step can span the whole chart. Move sideways into the open corner.
        if point.y < area.midY {
            return NSRect(x: max(area.minX, point.x - width), y: area.maxY - height, width: width, height: height)
        }
        return NSRect(x: min(point.x, area.maxX - width), y: area.minY, width: width, height: height)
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
                  let i = inserted.insert(at: degrees(p)) {
            willEdit()
            curve = inserted
            selected = i
        } else { return }
        changed()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let primary else { return }
        let p = convert(event.locationInWindow, from: nil)
        let rpm = ((p.y-area.minY) * ceilingRPM / area.height / rpmStep).rounded() * rpmStep
        let percent = rpm < primary.min / 2 ? nil : primary.percent(at: rpm)
        var draft = curve
        draft.move(selected, to: degrees(p), percent: percent)
        guard draft != curve else { return }
        if !moved { willEdit(); moved = true }
        curve = draft
        changed()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { dragging = false; hoverPoint = nil; needsDisplay = true }
}
