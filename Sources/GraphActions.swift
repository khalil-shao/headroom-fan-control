import AppKit

extension Graph {
    override var acceptsFirstResponder: Bool { true }

    func pointIndex(at position:NSPoint) -> Int? {
        let closest = curve.points.enumerated().map { i,point in
            let p = location(point)
            return (i, hypot(p.x-position.x,p.y-position.y))
        }.min { $0.1 < $1.1 }
        guard let closest, closest.1 <= 12 else { return nil }
        return closest.0
    }

    override func menu(for event:NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        return editMenu(at:convert(event.locationInWindow,from:nil))
    }

    func editMenu(at position:NSPoint) -> NSMenu? {
        guard let panel, area.insetBy(dx:-8,dy:-8).contains(position) else { return nil }
        hoverPoint = nil
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult
        func item(_ title:String, _ action:Selector, _ enabled:Bool = true) -> NSMenuItem {
            let option = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
            option.target = panel
            option.isEnabled = enabled
            return option
        }
        if let i = pointIndex(at:position) {
            selected = i
            changed()
            let point = curve.points[i]
            let unlocked = i < curve.points.count-1
            item(tr("编辑 %d °C · %d RPM…", Int(point.temp), Int(rpm(point))),#selector(Panel.editValue))
            item(tr("提高 %d RPM", Int(rpmStep)),#selector(Panel.nudge(_:)),unlocked && rpm(point) < rpm(curve.points[i+1])).tag = 1
            item(tr("降低 %d RPM", Int(rpmStep)),#selector(Panel.nudge(_:)),unlocked && rpm(point) > (i == 0 ? 0 : rpm(curve.points[i-1]))).tag = -1
            item(tr("移除控制点"),#selector(Panel.removePoint),unlocked && curve.points.count > 2)
        } else {
            let t = Int(degrees(position).rounded())
            var draft = curve
            let valid = draft.insert(at:Double(t)) != nil
            item(tr("在 %d °C 添加控制点", t),#selector(Panel.insertHere(_:)),valid).tag = t
        }
        menu.addItem(.separator())
        item(tr("撤销"),#selector(Panel.undoEdit),!panel.undoStack.isEmpty)
        item(tr("重做"),#selector(Panel.redoEdit),!panel.redoStack.isEmpty)
        item(tr("还原已应用曲线"),#selector(Panel.reload),panel.dirty)
        menu.addItem(.separator())
        item(tr("另存新曲线…"),#selector(Panel.saveAs))
        item(tr("导入曲线…"),#selector(Panel.importCurve))
        item(tr("导出当前曲线…"),#selector(Panel.exportCurve))
        return menu
    }

    func adjust(tempDelta:Double = 0, rpmDelta:Double = 0) {
        guard curve.points.indices.contains(selected) else { return }
        let old = curve.points[selected]
        var copy = curve
        var percent = old.percent
        if rpmDelta != 0, let primary {
            let requested = rpm(old) + rpmDelta
            percent = rpmDelta < 0 && rpm(old) <= primary.min ? nil : primary.percent(at: requested)
        }
        copy.move(selected, to: old.temp + tempDelta, percent: percent)
        guard copy != curve else { NSSound.beep(); return }
        willEdit()
        curve = copy
        hoverPoint = nil
        changed()
    }

    override func keyDown(with event:NSEvent) {
        switch event.keyCode {
        case 123: adjust(tempDelta:-1)
        case 124: adjust(tempDelta:1)
        case 125: adjust(rpmDelta:-rpmStep)
        case 126: adjust(rpmDelta:rpmStep)
        case 51,117: panel?.removePoint()
        case 36: panel?.editValue()
        default: super.keyDown(with:event)
        }
    }
}

extension Panel {
    @objc func insertHere(_ sender:NSMenuItem) {
        var copy = graph.curve
        guard let index = copy.insert(at:Double(sender.tag)) else { return }
        checkpoint()
        graph.curve = copy
        graph.selected = index
        sync()
    }

    @objc func editValue() {
        let field = speed.isEnabled ? speed : temperature
        window.makeFirstResponder(field)
        field.selectText(nil)
    }

    @objc func nudge(_ sender:NSMenuItem) {
        graph.adjust(rpmDelta:Double(sender.tag)*graph.rpmStep)
    }
}
