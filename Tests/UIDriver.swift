#if DEBUG
import AppKit

@MainActor
enum UIDriver {
    static func run(_ window: NSWindow, workspace: Workspace, root: URL) async {
        let fm = FileManager.default
        do {
            try require(workspace.snapshot == nil && workspace.progress == nil
                        && workspace.storageOverview == nil && workspace.homeVolume != nil,
                        "startup volume is available before a file walk")
            for (x, expected) in [(195.0, Section.clean), (320, .apps), (440, .system), (75, .home)] {
                click(window, x: x, fromTop: 79)
                try await wait("navigate to \(expected.rawValue)") { workspace.section == expected }
                try require(workspace.progress == nil && workspace.snapshot == nil, "navigation does not scan")
            }

            key(window, "k", code: 40, modifiers: .command)
            try await wait("Command–K opens palette") { workspace.showCommands && window.attachedSheet != nil }
            try await Task.sleep(for: .milliseconds(180))
            let palette = window.attachedSheet!
            key(palette, "s", code: 1)
            key(palette, "y", code: 16)
            key(palette, "s", code: 1)
            key(palette, "\r", code: 36)
            try await wait("keyboard opens System") { workspace.section == .system && !workspace.showCommands }
            try await wait("palette closed") { window.attachedSheet == nil }
            click(window, x: 75, fromTop: 79)
            try await wait("return Home") { workspace.section == .home }
            try await Task.sleep(for: .milliseconds(250))
            try require(workspace.snapshot == nil && workspace.progress == nil, "idle before first scan")

            click(window, x: window.frame.width - 75, fromTop: 28)
            try await wait("analyze startup disk without a folder picker") {
                workspace.storageOverview != nil && workspace.progress == nil
            }
            let overview = workspace.storageOverview!
            try require(!workspace.showScope && workspace.scope == nil && workspace.snapshot == nil,
                        "startup storage does not change the Clean scope")
            try require(overview.totals.classifiedSegments[StorageGroup.apps.rawValue] > 0
                        && overview.totals.classifiedSegments[StorageGroup.caches.rawValue] > 0
                        && overview.totals.classifiedSegments[StorageGroup.aiModels.rawValue] > 0
                        && overview.hasDownloads
                        && overview.totals.classifiedSegments[StorageGroup.downloads.rawValue] > 0,
                        "Home shows apps, caches, models, and downloads")
            try require(overview.userCacheFolders?.first(where: { $0.name == "Fixture" })?.bytes ?? 0 > 0
                        && overview.userCacheFolders?.contains {
                            $0.path.hasSuffix("/Caches/unattributed") && $0.name == nil
                        } == true, "Home shows both attributed and unattributed cache folders")
            try await Task.sleep(for: .milliseconds(1100))
            try capture(window, to: root.appendingPathComponent("home-storage.png"))
            click(window, x: window.frame.width - 215, fromTop: 491)
            try await wait("open cache details from whitespace inside the storage row") { window.attachedSheet != nil }
            try await Task.sleep(for: .milliseconds(180))
            key(window.attachedSheet!, "\r", code: 36)
            try await wait("storage details close") { window.attachedSheet == nil }

            let projects = root.appendingPathComponent("Projects")
            click(window, x: 195, fromTop: 79)
            try await wait("open Clean before selecting a folder") { workspace.section == .clean }
            click(window, x: window.frame.width - 54, fromTop: 28)
            try await wait("first-use scope sheet") { workspace.showScope && window.attachedSheet != nil }
            try await Task.sleep(for: .milliseconds(180))
            key(window.attachedSheet!, "\u{1b}", code: 53)
            try await wait("scope sheet closes") { window.attachedSheet == nil }
            workspace.scan(Scope(folder: projects.path, includeKnownCaches: true))
            try await wait("initial scan") { workspace.snapshot != nil && workspace.progress == nil }
            let first = workspace.snapshot!
            try require(first.scope.folder == projects.path, "scanner uses the selected scope")
            try require(first.verifiedDevCandidates == true && first.candidates.contains {
                $0.kind == .appCache && $0.name == "Fixture"
            } && first.candidates.contains {
                $0.kind == .uv && !$0.kind.isDev
            }, "Clean identifies user caches and validates development candidates")
            let node = first.candidates.first { $0.kind == .node }!
            try await Task.sleep(for: .milliseconds(1050))
            try Data(repeating: 35, count: 320_000).write(to: node.url.appendingPathComponent("extra"))
            click(window, x: window.frame.width - 54, fromTop: 28)
            try await wait("scan button") { workspace.snapshot?.id != first.id && workspace.progress == nil }
            let second = workspace.snapshot!
            try require(workspace.storageOverview?.id == overview.id, "custom scans preserve startup storage")
            let latest = second.candidates.first { $0.kind == .node }!
            let history = History.entries(for: latest, in: workspace.saved.scans, current: second)
            try require(history.count == 2 && (history.last?.delta ?? 0) > 0, "two scan observations")
            click(window, x: 195, fromTop: 79)
            try await wait("open Clean") { workspace.section == .clean }
            try await Task.sleep(for: .milliseconds(220))
            click(window, x: 220, fromTop: 427)
            try await wait("focus Dev row") { workspace.focused == latest.id }
            try require(workspace.checked.isEmpty, "focus does not check row")
            click(window, x: 35, fromTop: 427)
            try await wait("check Dev row") { workspace.checked == [latest.id] }
            try await Task.sleep(for: .milliseconds(1250))
            let darkCapture = root.appendingPathComponent("clean-dev.png")
            let idleCapture = root.appendingPathComponent("idle.png")
            try capture(window, to: darkCapture)
            try await Task.sleep(for: .milliseconds(360))
            try capture(window, to: idleCapture)
            let idlePixelsMatch = try Data(contentsOf: darkCapture) == Data(contentsOf: idleCapture)
            try require(idlePixelsMatch, "unchanged pixels after the scan animation settles")

            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                for (x, section) in [(75.0, Section.home), (195.0, .clean)] {
                    click(window, x: x, fromTop: 79)
                    try await wait("return to \(section.rawValue)") { workspace.section == section }
                    let volume = (section == .home ? workspace.homeVolume : workspace.activeVolume)!
                    try await Task.sleep(for: .milliseconds(225))
                    let unrevealed = try storageMapTailBrightness(window, volume: volume)
                    try await Task.sleep(for: .milliseconds(1200))
                    let revealed = try storageMapTailBrightness(window, volume: volume)
                    try require(unrevealed < revealed * 0.9, "the fill reveals the far end when returning to \(section.rawValue)")
                    try require(workspace.progress == nil && workspace.snapshot?.id == second.id
                                && workspace.storageOverview?.id == overview.id, "replaying the bar reuses saved results")
                }
            }

            click(window, x: window.frame.width - 61, fromTop: 145)
            try await Task.sleep(for: .milliseconds(320))
            let classifiedCapture = root.appendingPathComponent("clean-dev-classified.png")
            try capture(window, to: classifiedCapture)
            let classifiedPixels = try saturatedPixels(in: classifiedCapture)
            let volumePixels = try saturatedPixels(in: darkCapture)
            try require(classifiedPixels > volumePixels + 100, "classified scale reveals the category colors")
            click(window, x: window.frame.width - 136, fromTop: 145)
            try await Task.sleep(for: .milliseconds(220))

            click(window, x: window.frame.width - 131, fromTop: 28)
            try await wait("light appearance") { !workspace.darkAppearance }
            try await Task.sleep(for: .milliseconds(400))
            let lightCapture = root.appendingPathComponent("clean-dev-light.png")
            try capture(window, to: lightCapture)
            let darkMap = try storageMapImage(in: darkCapture)
            let lightMap = try storageMapImage(in: lightCapture)
            try require(darkMap == lightMap, "the storage map keeps the same background and colors in both themes")
            click(window, x: window.frame.width - 131, fromTop: 28)
            try await wait("dark appearance") { workspace.darkAppearance }

            let normalFrame = window.frame
            window.setContentSize(NSSize(width: 760, height: 590))
            try await Task.sleep(for: .milliseconds(250))
            try require(workspace.focused == latest.id && workspace.checked == [latest.id], "resize preserves selection")
            try capture(window, to: root.appendingPathComponent("compact.png"))
            window.setFrame(normalFrame, display: true)
            try await Task.sleep(for: .milliseconds(200))

            let many = root.appendingPathComponent("Many")
            workspace.scan(Scope(folder: many.path, includeKnownCaches: false))
            let cancelStarted = ProcessInfo.processInfo.systemUptime
            click(window, x: 440, fromTop: 79)
            try await wait("navigate during scan") { workspace.section == .system && workspace.progress != nil }
            try await wait("progress updates on System") { (workspace.progress?.files ?? 0) > 0 }
            let walked = workspace.progress!.files
            click(window, x: window.frame.width - 82, fromTop: 124)
            try await wait("cancel button") { workspace.progress == nil && workspace.scanMessage?.hasPrefix("Scan canceled") == true }
            try require(workspace.snapshot?.id == second.id, "cancellation keeps previous scan")
            let cancelSeconds = ProcessInfo.processInfo.systemUptime - cancelStarted

            click(window, x: 195, fromTop: 79)
            try await wait("return to Clean") { workspace.section == .clean }
            click(window, x: window.frame.width - 110, fromTop: window.frame.height - 32)
            try await wait("review sheet") { workspace.review?.items.first?.candidate.path == latest.path && window.attachedSheet != nil }
            try require(fm.fileExists(atPath: latest.path), "review does not move candidate")
            // shortcut: invoke the confirmed action here until the runner can target sheet buttons reliably.
            workspace.confirm(workspace.review!)
            try await wait("confirmation dismisses the review") { workspace.review == nil }
            try await wait("real Trash and operation log") { workspace.showLog && workspace.records.contains { $0.path == latest.path && $0.trashed } }
            try require(!fm.fileExists(atPath: latest.path), "candidate left original location")

            let metrics = "scan files=\(first.files) duration=\(first.seconds)\n"
                + "rescan files=\(second.files) duration=\(second.seconds) delta=\(history.last!.delta!)\n"
                + "cancel files at last progress batch=\(walked) seconds from scan start=\(cancelSeconds)\n"
                + "Native controls: startup storage without a folder picker, independent folder scan, idle navigation, Command–K, first-use scope sheet, scan, row focus, separate checkbox, appearance, resize, cancel, review, Trash and log.\n"
            try Data(metrics.utf8).write(to: root.appendingPathComponent("scenario-result"), options: .atomic)
        } catch {
            try? capture(window.attachedSheet ?? window, to: root.appendingPathComponent("failure.png"))
            let context = "review=\(workspace.review != nil), busy=\(workspace.busy ?? "none"), log=\(workspace.showLog), outcomes=\(workspace.records.map(\.outcome.rawValue))"
            try? Data("FAIL: \(error.localizedDescription) · \(context)".utf8)
                .write(to: root.appendingPathComponent("scenario-result"), options: .atomic)
        }
    }

    private static func click(_ window: NSWindow, x: CGFloat, fromTop: CGFloat) {
        let point = NSPoint(x: x, y: window.frame.height - fromTop)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    private static func key(_ window: NSWindow, _ text: String, code: UInt16,
                            modifiers: NSEvent.ModifierFlags = []) {
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil,
                                        characters: text, charactersIgnoringModifiers: text, isARepeat: false,
                                        keyCode: code) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    private static func wait(_ label: String, until predicate: () -> Bool) async throws {
        for _ in 0..<600 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "Lastre UI verification", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out: \(label)"])
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ label: String) throws {
        if !condition() {
            throw NSError(domain: "Lastre UI verification", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed: \(label)"])
        }
    }

    private static func saturatedPixels(in url: URL) throws -> Int {
        let image = NSBitmapImageRep(data: try Data(contentsOf: url))!
        let rows = stride(from: image.pixelsHigh * 27 / 100, to: image.pixelsHigh * 37 / 100, by: 3)
        var count = 0
        for y in rows {
            for x in stride(from: 0, to: image.pixelsWide, by: 2) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let bright = max(color.redComponent, color.greenComponent, color.blueComponent)
                let dark = min(color.redComponent, color.greenComponent, color.blueComponent)
                if bright - dark > 0.20 { count += 1 }
            }
        }
        return count
    }

    private static func storageMapImage(in capture: URL) throws -> Data {
        let bitmap = NSBitmapImageRep(data: try Data(contentsOf: capture))!
        let scale = CGFloat(bitmap.pixelsHigh) / bitmap.size.height
        let region = CGRect(x: 38 * scale, y: 182 * scale,
                            width: CGFloat(bitmap.pixelsWide) - 76 * scale, height: 72 * scale)
        guard let map = bitmap.cgImage?.cropping(to: region),
              let pixels = NSBitmapImageRep(cgImage: map).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return pixels
    }

    private static func storageMapTailBrightness(_ window: NSWindow, volume: Volume) throws -> CGFloat {
        let bitmap = try snapshot(window)
        let scale = CGFloat(bitmap.pixelsWide) / window.frame.width
        let occupied = (window.frame.width - 54) * CGFloat(volume.used) / CGFloat(volume.capacity)
        let start = Int((27 + 0.72 * occupied) * scale)
        let end = Int((27 + 0.90 * occupied) * scale)
        var brightness: CGFloat = 0
        for y in stride(from: Int(184 * scale), to: Int(252 * scale), by: 2) {
            for x in stride(from: start, to: end, by: 2) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                    brightness += max(color.redComponent, color.greenComponent, color.blueComponent)
                }
            }
        }
        return brightness
    }

    private static func snapshot(_ window: NSWindow) throws -> NSBitmapImageRep {
        guard let view = window.contentView?.superview,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        window.displayIfNeeded()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private static func capture(_ window: NSWindow, to url: URL) throws {
        let bitmap = try snapshot(window)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
#endif
