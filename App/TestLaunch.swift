import AppKit

enum TestLaunch {
    @MainActor static var local: LocalPaths? {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["LASTRE_TEST_ROOT"] {
            let url = canonicalURL(URL(fileURLWithPath: value))
            let temp = canonicalURL(files.temporaryDirectory).path
            if isInside(url.path, temp), url.lastPathComponent.hasPrefix("Lastre-ui-"),
               (try? Eligibility.realEntry(url.path))?.st_uid == getuid() {
                return LocalPaths(home: url, state: url.appendingPathComponent("State"))
            }
        }
        #endif
        return nil
    }

    @MainActor static func ready(_ window: NSWindow, workspace: Workspace) {
        #if DEBUG
        guard let local else { return }
        let target = local.home.appendingPathComponent("ready")
        let value = "\(ProcessInfo.processInfo.systemUptime) \(window.windowNumber)\n"
        try? Data(value.utf8).write(to: target, options: .atomic)
        if ProcessInfo.processInfo.environment["LASTRE_TEST_SCENARIO"] == "full" {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            Task { await UIDriver.run(window, workspace: workspace, root: local.home) }
        }
        #endif
    }
}
