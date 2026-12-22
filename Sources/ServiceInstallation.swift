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
        guard !installingService, canInstallService, let installer else { return }
        installingService = true
        let prompt = NSAlert()
        prompt.messageText = tr("安装风扇服务？")
        prompt.informativeText = tr("调速需要管理员授权。请先退出其他风扇控制软件。安装后默认由系统自动调速。只看温度和转速可选「仅监控」，以后可右键点击菜单栏图标安装。")
        prompt.addButton(withTitle: tr("安装服务"))
        prompt.addButton(withTitle: tr("仅监控"))
        guard prompt.runModal() == .alertFirstButtonReturn else {
            installingService = false
            preferences.set(true, forKey: "monitorOnly")
            return
        }

        // Escape the AppleScript literal, then let AppleScript quote the path for the shell.
        let path = installer.path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        do shell script ("SUDO_USER=\(getuid()) /bin/bash " & quoted form of "\(path)" & " --bundled") with administrator privileges
        """
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            let success = result != nil && error == nil
            let cancelled = error?[NSAppleScript.errorNumber] as? Int == -128
            let description = error?[NSAppleScript.errorMessage] as? String
            DispatchQueue.main.async {
                self.installingService = false
                if cancelled { return }
                guard success else {
                    let alert = NSAlert()
                    alert.messageText = tr("风扇服务安装失败")
                    alert.informativeText = description ?? tr("仅监控")
                    alert.runModal()
                    return
                }
                self.preferences.removeObject(forKey: "monitorOnly")
                self.refresh()
                self.message(tr("风扇服务已安装"))
            }
        }
    }
}
