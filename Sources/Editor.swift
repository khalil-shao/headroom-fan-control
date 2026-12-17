import AppKit

struct EditState: Equatable {
    var curve: FanConfig
    var selected: Int
    var name: String?
}

extension Panel {
    var editState: EditState {
        EditState(curve:graph.curve, selected:graph.selected, name:editingName)
    }
    func checkpoint() {
        if undoStack.last != editState { undoStack.append(editState) }
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
        messageUntil = .distantPast
    }
    func restore(_ edit: EditState) {
        graph.curve = edit.curve
        graph.selected = edit.selected
        editingName = edit.name
        messageUntil = .distantPast
        sync()
    }
    @objc func undoEdit() {
        window.makeFirstResponder(nil)
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(editState)
        restore(previous)
    }
    @objc func redoEdit() {
        window.makeFirstResponder(nil)
        guard let next = redoStack.popLast() else { return }
        undoStack.append(editState)
        restore(next)
    }
    func resetEdits() {
        undoStack.removeAll()
        redoStack.removeAll()
        editingName = nil
    }

    var customName: String? {
        guard let name = editingName, !Library.presetNames.contains(name), profiles[name] != nil else { return nil }
        return name
    }

    @objc func manage(_ sender:NSButton) {
        window.makeFirstResponder(nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func action(_ title:String,_ selector:Selector,_ enabled:Bool = true) {
            let item = menu.addItem(withTitle:title,action:selector,keyEquivalent:"")
            item.isEnabled = enabled
            item.target = self
        }
        action(tr("另存新曲线…"),#selector(saveAs))
        if let name = customName {
            action(tr("更新「%@」", name),#selector(updateCustom),profiles[name] != graph.curve.points)
            action(tr("重命名…"),#selector(renameCustom))
            action(tr("删除曲线…"),#selector(deleteCustom))
        }
        menu.addItem(.separator())
        action(tr("导入曲线…"),#selector(importCurve))
        action(tr("导出当前曲线…"),#selector(exportCurve))
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:-3),in:sender)
    }

    func persist(_ updated: Profiles, name:String?) {
        do {
            try Library.save(updated,defaults:preferences)
            for key in [PowerKind.plugged.rawValue,PowerKind.battery.rawValue] {
                if let old = preferences.string(forKey:key), updated[old] == nil {
                    preferences.set(name,forKey:key)
                }
            }
            profiles = updated
            editingName = name
            settings.sync()
            sync()
            message(dirty ? tr("已保存到曲线库，应用后生效") : tr("曲线库已更新"))
        } catch { message(error.localizedDescription) }
    }
    @objc func saveAs() { askName(renaming:nil) }
    @objc func renameCustom() {
        if let name = customName { askName(renaming:name) }
    }
    func askName(renaming old:String?) {
        window.makeFirstResponder(nil)
        let dialog = NSAlert()
        dialog.messageText = old == nil ? tr("另存风扇曲线") : tr("重命名曲线")
        let field = NSTextField(frame:NSRect(x:0,y:0,width:280,height:26))
        field.placeholderString = tr("输入曲线名称")
        field.stringValue = old ?? ""
        dialog.accessoryView = field
        dialog.addButton(withTitle:tr("保存"))
        dialog.addButton(withTitle:tr("取消"))
        dialog.window.initialFirstResponder = field
        while dialog.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            if name == old { return }
            guard (1...30).contains(name.count), !Library.reservedNames.contains(name),
                  !names.contains(name), name.rangeOfCharacter(from:.controlCharacters) == nil else {
                dialog.informativeText = tr("请使用 1–30 个字符，名称须与现有曲线不同。")
                continue
            }
            var next = profiles
            if let old { next[name] = next.removeValue(forKey:old) }
            else { next[name] = graph.curve.points }
            persist(next,name:name)
            return
        }
    }
    @objc func updateCustom() {
        guard let name = customName else { return }
        var next = profiles
        next[name] = graph.curve.points
        persist(next,name:name)
    }
    @objc func deleteCustom() {
        guard let name = customName else { return }
        let alert = NSAlert()
        alert.messageText = tr("从 Headroom 中删除「%@」？", name)
        alert.informativeText = tr("当前运行的曲线会继续生效。")
        alert.addButton(withTitle:tr("取消"))
        alert.addButton(withTitle:tr("删除")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var next = profiles
        next.removeValue(forKey:name)
        persist(next,name:nil)
    }
}
