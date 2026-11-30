import AppKit
import SwiftUI

struct CleanView: View {
    @Bindable var workspace: Workspace
    let theme: Theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Order { case name, size, change }
    @State private var order = Order.size
    @State private var descending = true

    private var selected: [Candidate] { workspace.cleanCandidates.filter { workspace.checked.contains($0.id) } }
    private var focused: Candidate? { workspace.cleanCandidates.first { $0.id == workspace.focused } }

    private var changes: [String: Int64] {
        guard let current = workspace.snapshot,
              let previous = workspace.saved.scans.dropLast().last(where: {
                  $0.scope == current.scope && $0.rootIdentity == current.rootIdentity
              }) else { return [:] }
        let lookup = Dictionary(previous.candidates.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(uniqueKeysWithValues: current.candidates.compactMap { candidate in
            guard let previous = lookup[candidate.path], previous.identity == candidate.identity,
                  previous.kind == candidate.kind else { return nil }
            return (candidate.id, candidate.bytes - previous.bytes)
        })
    }

    var body: some View {
        Group {
            if workspace.cleanCategory == .models {
                VStack(spacing: 0) {
                    categoryPicker.padding(.horizontal, 17)
                    LocalModelsView(workspace: workspace, theme: theme)
                }
            } else {
                cleanup
            }
        }
        .onChange(of: workspace.cleanCategory) { _, category in
            if category != .models, let focused, focused.kind.isDev != (category == .dev) {
                workspace.focused = nil
            }
        }
    }

    private var cleanup: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    list
                    Rectangle().fill(theme.border).frame(width: 1)
                    inspector.frame(width: min(365, geometry.size.width * 0.34))
                }
            }
            Rectangle().fill(theme.border).frame(height: 1)
            HStack {
                Text("\(selected.count) selected · \(formatBytes(selected.reduce(0) { $0 + $1.bytes })) estimated")
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(selected.isEmpty ? theme.muted : theme.text)
                Spacer()
                Button { workspace.prepare(selected) } label: {
                    Label("Review Selection", systemImage: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                }
                .buttonStyle(PanelButton(theme: theme, accented: true))
                .disabled(selected.isEmpty || !workspace.canWork)
                .accessibilityIdentifier("reviewClean")
            }
            .padding(.horizontal, 25).padding(.vertical, 14)
        }
    }

    private var list: some View {
        let deltas = changes
        let candidates = workspace.cleanCandidates.filter { $0.kind.isDev == (workspace.cleanCategory == .dev) }
        let sorted = candidates.sorted { lhs, rhs in
            switch order {
            case .name: return descending ? lhs.name > rhs.name : lhs.name < rhs.name
            case .size:
                if lhs.bytes != rhs.bytes { return descending ? lhs.bytes > rhs.bytes : lhs.bytes < rhs.bytes }
            case .change:
                switch (deltas[lhs.id], deltas[rhs.id]) {
                case (let a?, let b?) where a != b: return descending ? a > b : a < b
                case (nil, _?): return false
                case (_?, nil): return true
                default: break
                }
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return VStack(spacing: 0) {
            categoryPicker
            HStack(spacing: 0) {
                Image(systemName: "checkmark.square").frame(width: 34, alignment: .leading).accessibilityHidden(true)
                sortButton("Folder", column: .name, alignment: .leading)
                sortButton("Size", column: .size, alignment: .trailing)
                    .frame(width: 87)
                sortButton("Change", column: .change, alignment: .trailing)
                    .frame(width: 120)
            }
            .foregroundStyle(theme.muted)
            .font(.system(size: 12, design: .monospaced))
            .padding(.horizontal, 11).padding(.bottom, 6)

            if sorted.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                if workspace.snapshot == nil {
                        Text("No completed scan").font(.headline)
                        Button("Choose Folder…", action: workspace.chooseScope)
                            .disabled(!workspace.canWork)
                } else if workspace.cleanCategory == .dev, workspace.snapshot?.verifiedDevCandidates != true {
                    Text("Scan again to verify development folders.").font(.headline)
                } else if workspace.cleanCategory == .caches, workspace.snapshot?.scope.includeKnownCaches == false {
                    Text("Recognized user caches are outside this scan.").font(.headline)
                    Button("Change Scan Scope…", action: workspace.chooseScope).disabled(!workspace.canWork)
                    } else {
                        Text(workspace.cleanCategory == .dev ? "No development candidates" : "No recognized user caches")
                            .font(.headline)
                        Text("Scan again to refresh these results.").foregroundStyle(theme.muted)
                    }
                    if let message = workspace.scanMessage { Text(message).font(.callout) }
                    Spacer(minLength: 0)
                }
                .padding(11)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(sorted) { candidate in
                            row(candidate, delta: deltas[candidate.id])
                        }
                    }
                }
                if let message = workspace.scanMessage, !message.hasPrefix("Scan complete") {
                    Text(message).lineLimit(1).font(.caption).foregroundStyle(theme.muted).padding(.vertical, 5)
                }
            }
            if let partial = workspace.partial {
                ScanIssues(snapshot: partial)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 17)
    }

    private var categoryPicker: some View {
        HStack {
            Picker("Clean category", selection: $workspace.cleanCategory.animation(
                reduceMotion ? nil : .easeOut(duration: 0.16)
            )) {
                Label("Caches", systemImage: "square.3.layers.3d").tag(CleanCategory.caches)
                Label("Dev", systemImage: "chevron.left.forwardslash.chevron.right").tag(CleanCategory.dev)
                Label("AI Models", systemImage: "cpu").tag(CleanCategory.models)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.large)
            .frame(width: 285)
            .accessibilityIdentifier("cleanCategory")
            Spacer()
            if workspace.cleanCategory != .models, let snapshot = workspace.snapshot {
                Button("Change Folder…", action: workspace.chooseScope)
                    .controlSize(.small)
                    .help(snapshot.scope.folder)
                    .disabled(!workspace.canWork)
            }
        }
        .padding(.vertical, 11)
    }

    private func sortButton(_ label: String, column: Order, alignment: Alignment) -> some View {
        Button {
            if order == column { descending.toggle() }
            else { order = column; descending = column != .name }
        } label: {
            HStack(spacing: 4) {
                Text(label)
                if order == column {
                    Image(systemName: descending ? "chevron.down" : "chevron.up").font(.system(size: 9))
                }
            }.frame(maxWidth: .infinity, alignment: alignment)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(label)")
        .accessibilityValue(order == column ? (descending ? "Descending" : "Ascending") : "")
    }

    private func row(_ candidate: Candidate, delta: Int64?) -> some View {
        let active = workspace.focused == candidate.id
        return HStack(spacing: 0) {
            Toggle(isOn: Binding(get: { workspace.checked.contains(candidate.id) },
                                 set: { if $0 { workspace.checked.insert(candidate.id) }
                                        else { workspace.checked.remove(candidate.id) } })) {
                Text("Include \(candidate.name)")
            }
            .toggleStyle(.checkbox).labelsHidden()
            .frame(width: 34, alignment: .leading)
            .accessibilityIdentifier("check.\(candidate.kind.rawValue)")
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { workspace.focused = candidate.id }
            } label: {
                HStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(Color(red: 0.25, green: 0.64, blue: 0.88))
                            .font(.system(size: 22))
                        Text(candidate.name).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(formatBytes(candidate.bytes)).frame(width: 87, alignment: .trailing)
                    Text(delta.map(formatDelta) ?? "No comparison")
                        .font(.system(size: delta == nil ? 11 : 13, design: .monospaced))
                        .foregroundStyle(delta == nil ? theme.muted : theme.text)
                        .frame(width: 120, alignment: .trailing)
                }
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? [.isSelected] : [])
            .accessibilityIdentifier("inspect.\(candidate.kind.rawValue)")
        }
        .font(.system(size: 13, design: .monospaced))
        .padding(.horizontal, 11)
        .background(active ? theme.accentFill : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .bottom) {
            if active {
                RoundedRectangle(cornerRadius: 7).strokeBorder(theme.accent.opacity(0.44))
                    .allowsHitTesting(false)
            } else {
                Rectangle().fill(theme.border).frame(height: 1).allowsHitTesting(false)
            }
        }
    }

    private var inspector: some View {
        ScrollView {
            if let focused, let snapshot = workspace.snapshot {
                VStack(alignment: .leading, spacing: 12) {
                    Label(focused.kind == .appCache ? focused.name : focused.kind.title, systemImage: "folder.fill")
                        .font(.system(size: 22, weight: .semibold)).labelStyle(InspectorTitleStyle())
                    PathText(path: focused.path).foregroundStyle(theme.muted)
                        .lineLimit(1).truncationMode(.middle).help(focused.path)
                    Rectangle().fill(theme.border).frame(height: 1)
                    Text(focused.kind.effect).font(.system(size: 13, design: .monospaced)).lineSpacing(3)
                    Rectangle().fill(theme.border).frame(height: 1)
                    let history = History.entries(for: focused, in: workspace.saved.scans, current: snapshot).reversed()
                    if history.isEmpty {
                        Text("No scan history").foregroundStyle(theme.muted)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(history.enumerated()), id: \.element.id) { index, entry in
                            HStack(alignment: .top, spacing: 10) {
                                VStack(spacing: 0) {
                                    Circle().strokeBorder(index == 0 ? theme.accent : theme.muted, lineWidth: 2)
                                        .frame(width: 11, height: 11)
                                    if index + 1 < history.count {
                                        Rectangle().fill(theme.accent.opacity(0.5)).frame(width: 1, height: 26)
                                    }
                                }.padding(.top, 3)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(displayDate(entry.date))
                                        .foregroundStyle(theme.muted)
                                    Text(formatBytes(entry.bytes) + "  ·  " + (entry.delta.map(formatDelta) ?? "No comparison"))
                                }
                                .font(.system(size: 11, design: .monospaced))
                            }
                        }
                    }
                    HStack {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(focused.path, forType: .string)
                        } label: { Label("Copy Path", systemImage: "doc.on.doc") }
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([focused.url])
                        } label: { Label("Show in Finder", systemImage: "arrow.up.right.square") }
                        Button { workspace.exclude(focused) } label: {
                            Label("Exclude from Suggestions", systemImage: "eye.slash").labelStyle(.iconOnly)
                        }
                        .help("Exclude from future suggestions")
                        .disabled(!workspace.canWork)
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 21).padding(.vertical, 17)
            } else {
                Text("Select a folder to inspect it.")
                    .foregroundStyle(theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(21)
            }
        }
    }
}

private struct InspectorTitleStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 11) {
            configuration.icon.foregroundStyle(Color(red: 0.26, green: 0.65, blue: 0.89))
            configuration.title
        }
    }
}


private struct ScanIssues: View {
    let snapshot: Snapshot
    @State private var showIssues = false

    var body: some View {
        Button("Scan Issues (\(snapshot.issueCount.formatted()))") { showIssues.toggle() }
            .controlSize(.small)
            .popover(isPresented: $showIssues) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(snapshot.issues) { issue in
                            PathText(path: issue.path)
                            Text(issue.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(15)
                }
                .frame(width: 430, height: 200)
            }
            .padding(4)
    }
}
