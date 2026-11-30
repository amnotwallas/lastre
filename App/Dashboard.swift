import AppKit
import SwiftUI

struct Theme: Equatable {
    let dark: Bool
    var top: Color { dark ? Color(red: 0.095, green: 0.106, blue: 0.116) : Color(red: 0.96, green: 0.97, blue: 0.96) }
    var bottom: Color { dark ? Color(red: 0.060, green: 0.070, blue: 0.080) : Color(red: 0.89, green: 0.92, blue: 0.92) }
    var surface: Color { dark ? .white.opacity(0.045) : .white.opacity(0.55) }
    var border: Color { dark ? .white.opacity(0.19) : .black.opacity(0.16) }
    var accent: Color { dark ? Color(red: 0.20, green: 0.94, blue: 0.93) : Color(red: 0.00, green: 0.37, blue: 0.40) }
    var accentFill: Color { accent.opacity(dark ? 0.13 : 0.10) }
    var text: Color { dark ? Color(red: 0.97, green: 0.94, blue: 0.90) : Color(red: 0.09, green: 0.13, blue: 0.14) }
    var muted: Color { dark ? Color(red: 0.67, green: 0.67, blue: 0.67) : Color(red: 0.32, green: 0.36, blue: 0.38) }

    func color(for group: StorageGroup) -> Color {
        switch group {
        case .apps: Color(red: 0.16, green: 0.57, blue: 0.90)
        case .projects: Color(red: 0.71, green: 0.36, blue: 0.75)
        case .caches: accent
        case .aiModels: dark ? Color(red: 0.35, green: 0.85, blue: 0.46)
            : Color(red: 0.16, green: 0.60, blue: 0.31)
        case .downloads: dark ? Color(red: 0.98, green: 0.48, blue: 0.62)
            : Color(red: 0.78, green: 0.25, blue: 0.45)
        case .other: Color(red: 0.88, green: 0.56, blue: 0.23)
        case .unclassified: dark ? Color(white: 0.40) : Color(white: 0.44)
        case .free: dark ? Color(white: 0.31) : Color(white: 0.52)
        }
    }
}

struct Dashboard: View {
    @Bindable var workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showKnown = true
    @State private var group: StorageGroup? = nil
    @State private var storageDetailsCategory: StorageGroup?

    private var dark: Bool { workspace.darkAppearance }
    private var theme: Theme { Theme(dark: dark) }

    var body: some View {
        VStack(spacing: 0) {
            header
            rule
            navigation
            rule
            if let progress = workspace.progress {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("\(fileCount(progress.files)) · \(formatBytes(progress.bytes)) measured")
                        .monospacedDigit()
                    Text(progress.path).lineLimit(1).truncationMode(.middle).foregroundStyle(theme.muted)
                    Spacer()
                    Button("Cancel Scan", action: workspace.cancelScan).accessibilityIdentifier("cancelScan")
                }
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 25).padding(.vertical, 7)
                rule
            } else if let busy = workspace.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(busy)
                    Spacer()
                }
                .padding(.horizontal, 25).padding(.vertical, 6)
                rule
            }
            if workspace.section == .home {
                StorageSummary(volume: workspace.homeVolume, totals: workspace.storageOverview?.totals ?? StorageTotals(),
                               hasBreakdown: workspace.storageOverview != nil, snapshotID: workspace.storageOverview?.id,
                               inventoryID: nil, downloadsMeasured: workspace.storageOverview?.hasDownloads == true,
                               group: $group, theme: theme)
                rule
            } else if workspace.section == .clean {
                StorageSummary(volume: workspace.activeVolume, totals: workspace.displayedStorageTotals,
                               hasBreakdown: workspace.snapshot != nil || workspace.modelInventory != nil,
                               snapshotID: workspace.snapshot?.id, inventoryID: workspace.modelInventory?.id,
                               group: $group, theme: theme)
                rule
            }
            switch workspace.section {
            case .home: home
            case .clean: CleanView(workspace: workspace, theme: theme)
            case .apps: AppsView(workspace: workspace, theme: theme)
            case .system: SystemView(workspace: workspace, theme: theme)
            }
        }
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [theme.top, theme.bottom, theme.top],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .sheet(isPresented: $workspace.showScope, onDismiss: {}) { scopeSheet }
        .sheet(isPresented: $workspace.showCommands) { CommandPalette(workspace: workspace) }
        .sheet(item: $workspace.review) { selection in reviewSheet(selection) }
        .sheet(isPresented: $workspace.showLog) { operationLog }
        .sheet(item: $storageDetailsCategory) { storageDetails($0) }
        .alert(appName, isPresented: Binding(get: { workspace.failure != nil },
                                              set: { if !$0 { workspace.failure = nil } })) {
            Button("OK") { workspace.failure = nil }
        } message: {
            Text(workspace.failure ?? "")
        }
    }

    private var rule: some View { Rectangle().fill(theme.border).frame(height: 1) }

    private var header: some View {
        ZStack {
            Label(workspace.machine, systemImage: "desktopcomputer")
                .font(.system(size: 16, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 16).padding(.vertical, 7)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border) }
                .accessibilityLabel("This Mac, \(workspace.machine)")
            HStack(spacing: 9) {
                HStack(spacing: 6) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 28, height: 28)
                            .accessibilityHidden(true)
                    }
                    Text(appName)
                        .font(.system(size: 23, weight: .semibold))
                }
                .padding(.leading, 108)
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { workspace.toggleAppearance() }
                } label: {
                    Image(systemName: dark ? "sun.max" : "moon.stars")
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 18, height: 17)
                }
                .buttonStyle(PanelButton(theme: theme))
                .help(dark ? "Switch to light mode" : "Switch to dark mode")
                .accessibilityLabel(dark ? "Switch to light mode" : "Switch to dark mode")
                .accessibilityIdentifier("appearance")
                Button(action: workspace.scanAgain) {
                    Label(workspace.section == .home ? "Analyze Storage" : "Scan", systemImage: "arrow.clockwise")
                        .font(.system(size: 15, weight: .medium))
                }
                .buttonStyle(PanelButton(theme: theme, accented: true))
                .disabled(!workspace.canWork)
                .accessibilityIdentifier("scan")
            }
        }
        .padding(.trailing, 18).frame(height: 54)
    }

    private var navigation: some View {
        HStack(spacing: 10) {
            ForEach(Section.allCases) { section in
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { workspace.section = section }
                } label: {
                    Label(section.rawValue, systemImage: section.icon)
                        .font(.system(size: 16, weight: .medium))
                        .frame(minWidth: 86)
                }
                .buttonStyle(PanelButton(theme: theme, accented: workspace.section == section,
                                        bare: workspace.section != section))
                .accessibilityAddTraits(workspace.section == section ? [.isSelected] : [])
                .accessibilityIdentifier("nav.\(section)")
            }
            Spacer()
            Button {
                workspace.showCommands = true
            } label: {
                Label("Find actions", systemImage: "magnifyingglass")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(PanelButton(theme: theme, bare: true))
            .help("Find Actions (⌘K)")
        }
        .padding(.horizontal, 23).frame(height: 49)
    }

    private var home: some View {
        let report = workspace.storageOverview
        let volume = workspace.homeVolume
        let totals = (report?.totals ?? StorageTotals()).segments(used: volume?.used ?? 0, free: volume?.free ?? 0)
        return ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Startup Disk", systemImage: "internaldrive")
                            .font(.title2.weight(.semibold))
                        if let report {
                            let status = report.issueCount > 0 ? "Partial analysis" : "Last analyzed"
                            Text("\(status) · \(displayDate(report.date)) · \(fileCount(report.files))")
                                .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
                        } else {
                            Text("Analyze storage to see what occupies this Mac.")
                                .font(.callout).foregroundStyle(theme.muted)
                        }
                    }
                    Spacer()
                    Button("Operation Log", action: workspace.showOperationLog)
                        .buttonStyle(PanelButton(theme: theme))
                }
                if let message = workspace.storageAnalysisMessage {
                    Text(message).font(.callout).foregroundStyle(theme.muted)
                }

                VStack(spacing: 0) {
                    ForEach(StorageGroup.chartOrder.filter { $0 != .free }, id: \.self) { item in
                        let amount = totals[item.rawValue]
                        let hasAmount = !item.isClassified || (report != nil && (item != .downloads || report?.hasDownloads == true))
                        Button {
                            storageDetailsCategory = item
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.icon)
                                    .foregroundStyle(theme.color(for: item))
                                    .frame(width: 17)
                                    .accessibilityHidden(true)
                                Text(item.title).font(.system(size: 13, weight: .medium))
                                    .frame(width: 100, alignment: .leading)
                                Text(storageDescription(item))
                                    .font(.system(size: 12)).foregroundStyle(theme.muted)
                                    .lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 8)
                                Text(volume != nil && hasAmount ? formatBytes(amount) : "—")
                                    .font(.system(size: 12, design: .monospaced)).monospacedDigit()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(theme.muted)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("storageDetails.\(item.rawValue)")
                        if item != .unclassified { rule }
                    }
                }
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 9))
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(theme.border).allowsHitTesting(false) }
                .accessibilityIdentifier("startupBreakdown")

                if let report, report.issueCount > 0 {
                    DisclosureGroup("Locations that could not be read (\(report.issueCount.formatted()))") {
                        ForEach(report.issues) { issue in
                            VStack(alignment: .leading, spacing: 4) {
                                PathText(path: issue.path)
                                Text(issue.reason).foregroundStyle(theme.muted).font(.callout)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                if !workspace.saved.excluded.isEmpty {
                    DisclosureGroup("Excluded paths (\(workspace.saved.excluded.count))") {
                        ForEach(workspace.saved.excluded.sorted(), id: \.self) { path in
                            HStack {
                                PathText(path: path)
                                Spacer()
                                Button("Allow Again") { workspace.restoreExclusion(path) }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(29)
        }
    }

    private func storageDetails(_ category: StorageGroup) -> some View {
        let report = workspace.storageOverview
        let volume = workspace.homeVolume
        let total = (report?.totals ?? StorageTotals()).segments(used: volume?.used ?? 0, free: volume?.free ?? 0)
        let measured = total[category.rawValue]
        let locations = report?.locations?.filter { $0.category == category }.sorted { $0.bytes > $1.bytes }
        let downloadsUnavailable = category == .downloads && report?.hasDownloads != true
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(category.title, systemImage: category.icon).font(.title2.weight(.semibold))
                Spacer()
                if volume != nil && !downloadsUnavailable && (report != nil || !category.isClassified) {
                    Text(formatBytes(measured))
                        .font(.system(.title3, design: .monospaced)).monospacedDigit()
                }
            }
            Text(storageDescription(category)).foregroundStyle(.secondary)
            if let capacity = volume?.capacity, capacity > 0, measured > 0 {
                let share = Double(measured) / Double(capacity)
                let formatted = share < 0.0001 ? "<0.01%" : share.formatted(.percent.precision(.fractionLength(2)))
                Text("\(formatted) of startup disk capacity").font(.callout)
            }
            if category == .unclassified {
                Text("This is the difference between the space macOS reports as used and the locations Lastre measured.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if downloadsUnavailable {
                Text("Run Analyze Storage to measure Downloads. If it stays unavailable, check Lastre’s access to Downloads in System Settings.")
                    .foregroundStyle(.secondary)
            } else if let locations {
                if locations.isEmpty {
                    Text("No locations measured for this category.").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(locations) { location in
                                storageLocationRow(location)
                            }
                            if category == .caches, let folders = report?.userCacheFolders, !folders.isEmpty {
                                Text("Folders in ~/Library/Caches").font(.headline).padding(.top, 8)
                                ForEach(folders) { folder in
                                    storageLocationRow(folder, showsName: true)
                                }
                            } else if category == .caches, report?.userCacheFolders == nil {
                                Text("Run Analyze Storage to refresh the user cache breakdown.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxHeight: category == .caches ? 400 : 235)
                    Text("Estimated space on this disk. Unreadable paths and mounted volumes are excluded.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Run Analyze Storage to see which locations contribute to this category.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done") { storageDetailsCategory = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 585)
    }

    private func storageLocationRow(_ location: StorageLocation, showsName: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if showsName {
                        Text(location.name ?? URL(fileURLWithPath: location.path).lastPathComponent)
                            .font(.callout.weight(.medium)).lineLimit(1)
                    }
                    PathText(path: location.path).lineLimit(2).truncationMode(.middle)
                        .foregroundStyle(showsName ? .secondary : .primary)
                }
                Spacer(minLength: 12)
                Text(formatBytes(location.bytes)).monospaced()
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: location.path)])
                } label: {
                    Label("Show in Finder", systemImage: "arrow.up.right.square").labelStyle(.iconOnly)
                }
            }
            Divider()
        }
    }

    private func storageDescription(_ group: StorageGroup) -> String {
        switch group {
        case .apps: "Installed apps and their bundles"
        case .projects: "Common development folders"
        case .caches: "User, shared, and development caches"
        case .aiModels: "Discovered local model files"
        case .downloads: "Files in your Downloads folder"
        case .other: "Music, Movies, and Public folders"
        case .unclassified: "System data and storage outside the measured locations"
        case .free: "Available storage"
        }
    }

    private var scopeSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Scan scope").font(.title2.weight(.semibold))
            Text("Choose a folder on this Mac. You can also include recognized caches in your home folder.")
                .foregroundStyle(.secondary)
            Toggle("Include recognized user caches", isOn: $showKnown)
            HStack {
                Spacer()
                Button("Cancel") { workspace.showScope = false }
                    .keyboardShortcut(.cancelAction)
                Button("Choose Folder…") {
                    workspace.showScope = false
                    Task { @MainActor in
                        workspace.pickFolder(includeKnownCaches: showKnown)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 465)
    }

    private func reviewSheet(_ selection: Workspace.Review) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review selection").font(.title2.weight(.semibold))
            Text("\(selection.items.count) \(selection.items.count == 1 ? "item" : "items") · \(formatBytes(selection.bytes)) estimated on disk")
                .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(selection.items) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.candidate.name).font(.headline)
                                Spacer()
                                Text(formatBytes(item.fingerprint.bytes)).monospaced()
                            }
                            PathText(path: item.candidate.path)
                            Text(item.candidate.kind.effect).font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                    }
                }
            }
            .frame(minHeight: 100, idealHeight: 180, maxHeight: 290)
            HStack {
                Spacer()
                Button("Cancel") { workspace.review = nil }.keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive) { workspace.confirm(selection) }
                    .accessibilityIdentifier("confirmTrash")
            }
        }
        .padding(24).frame(width: 585)
    }

    private var operationLog: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Operation log").font(.title2.weight(.semibold))
            if let report = workspace.operationReport { Text(report).font(.callout) }
            if let report = workspace.maintenanceReport { Text(report).font(.callout) }
            if workspace.records.isEmpty {
                Text("No operations recorded.").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(workspace.records) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.outcome.rawValue).font(.headline)
                            PathText(path: record.path)
                            Text(displayDate(record.date)
                                 + " · " + formatBytes(record.bytes)).font(.caption).foregroundStyle(.secondary)
                            if let detail = record.detail {
                                Text(detail).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                    }
                }
            }.frame(minHeight: 200, maxHeight: 320)
            HStack {
                Spacer()
                Button("Done") { workspace.showLog = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 590)
    }
}

struct PanelButton: ButtonStyle {
    let theme: Theme
    var accented = false
    var bare = false
    var horizontalPadding: CGFloat = 12
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, horizontalPadding).padding(.vertical, 8)
            .contentShape(Rectangle())
            .foregroundStyle(accented ? theme.accent : theme.text)
            .background(accented ? theme.accentFill : bare ? .clear : theme.surface,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(
                accented ? theme.accent.opacity(0.66) : bare ? .clear : theme.border
            ).allowsHitTesting(false) }
            .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.72 : 1)
    }
}

struct PathText: View {
    let path: String

    var body: some View {
        Text(path).font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
    }
}

struct CommandPalette: View {
    @Bindable var workspace: Workspace
    @State private var query = ""
    @State private var index = 0
    @FocusState private var editing: Bool

    private var matches: [Section] {
        Section.allCases.filter { query.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find actions…", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .onChange(of: query) { index = 0 }
                .onSubmit { if matches.indices.contains(index) { open(matches[index]) } }
                .onMoveCommand { direction in
                    guard !matches.isEmpty else { return }
                    if direction == .down { index = (index + 1) % matches.count }
                    if direction == .up { index = (index + matches.count - 1) % matches.count }
                }
            if matches.isEmpty { Text("No matching actions.").foregroundStyle(.secondary) }
            ForEach(Array(matches.enumerated()), id: \.element.id) { offset, section in
                Button { open(section) } label: {
                    Label(section.rawValue, systemImage: section.icon)
                        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                        .background(index == offset ? Color.accentColor.opacity(0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain)
            }
        }
        .padding(18).frame(width: 375)
        .onAppear { editing = true }
    }

    private func open(_ section: Section) {
        workspace.section = section
        workspace.showCommands = false
    }
}
