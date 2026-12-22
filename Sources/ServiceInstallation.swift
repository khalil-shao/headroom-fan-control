import AppKit

extension Panel {
    private var installer: URL? {
        Bundle.main.url(forResource: "install-service", withExtension: "sh")
    }

    var canInstallService: Bool {
        let existing = [Paths.dir.path, "/Library/LaunchDaemons/local.fancurve.daemon.plist",
                        "/Library/PrivilegedHelperTools/fancurved"]
        return installer != nil && !existing.contains(where: FileManager.default.fileExists(atPath:))
    }

    @objc func offerServiceInstallation() {
        guard canInstallService, let installer else { return }
        let prompt = NSAlert()
        prompt.messageText = tr("安装风扇服务？")
        prompt.informativeText = tr("调速需要管理员授权。请先退出其他风扇控制软件。安装后默认由系统自动调速。只看温度和转速可选「仅监控」，以后可右键点击菜单栏图标安装。")
        prompt.addButton(withTitle: tr("安装服务"))
        prompt.addButton(withTitle: tr("仅监控"))
        guard prompt.runModal() == .alertFirstButtonReturn else {
            preferences.set(true, forKey: "monitorOnly")
            return
        }

        // Escape the AppleScript literal, then let AppleScript quote the path for the shell.
        let path = installer.path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        do shell script ("SUDO_USER=\(getuid()) /bin/bash " & quoted form of "\(path)" & " --bundled") with administrator privileges
        """
        var error: NSDictionary?
        guard NSAppleScript(source: source)?.executeAndReturnError(&error) != nil, error == nil else {
            if error?[NSAppleScript.errorNumber] as? Int == -128 { return }
            let alert = NSAlert()
            alert.messageText = tr("风扇服务安装失败")
            alert.informativeText = error?[NSAppleScript.errorMessage] as? String ?? tr("仅监控")
            alert.runModal()
            return
        }
        preferences.removeObject(forKey: "monitorOnly")
        refresh()
        message(tr("风扇服务已安装"))
    }
}
