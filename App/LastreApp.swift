import AppKit
import SwiftUI

var appName: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? ProcessInfo.processInfo.processName
}

@main
struct LastreApp: App {
    @NSApplicationDelegateAdaptor(LastreAppDelegate.self) private var appDelegate
    @State private var workspace: Workspace = {
        if let local = TestLaunch.local { return Workspace(local: local, startupRoot: local.home) }
        return Workspace(local: .standard)
    }()

    var body: some Scene {
        Window(appName, id: "main") {
            Dashboard(workspace: workspace)
                .preferredColorScheme(workspace.darkAppearance ? .dark : .light)
                .environment(\.locale, Locale(identifier: "en_US"))
                .frame(minWidth: 760, minHeight: 590)
                .ignoresSafeArea(.container, edges: .top)
                #if DEBUG
                .background {
                    WindowMarker { window in
                        TestLaunch.ready(window, workspace: workspace)
                    }
                }
                #endif
        }
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1080, height: 690)
        .commands {
            CommandMenu("Actions") {
                Button("Find Actions…") { workspace.showCommands = true }
                    .keyboardShortcut("k", modifiers: .command)
                Button(workspace.section == .home ? "Analyze Storage" : "Scan") { workspace.scanAgain() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!workspace.canWork)
            }
        }
    }
}

private final class LastreAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let application = notification.object as? NSApplication,
              let filename = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let url = Bundle.main.url(forResource: filename, withExtension: nil),
              let icon = NSImage(contentsOf: url) else { return }
        application.applicationIconImage = icon
    }
}

#if DEBUG
private struct WindowMarker: NSViewRepresentable {
    let ready: (NSWindow) -> Void

    func makeNSView(context: Context) -> Marker {
        let view = Marker()
        view.ready = ready
        return view
    }

    func updateNSView(_ nsView: Marker, context: Context) {}

    final class Marker: NSView {
        var ready: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let ready else { return }
            self.ready = nil
            DispatchQueue.main.async {
                window.displayIfNeeded()
                ready(window)
            }
        }
    }
}

#endif
