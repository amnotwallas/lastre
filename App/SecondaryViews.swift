import AppKit
import SwiftUI

struct AppsView: View {
    @Bindable var workspace: Workspace
    let theme: Theme
    @State private var query = ""

    private var matches: [InstalledApp] {
        (workspace.apps ?? []).filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.bundleID.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 13) {
                Text("Applications").font(.title2.weight(.semibold))
                TextField("Filter by name or bundle ID", text: $query)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button(workspace.apps == nil ? "Find Installed Apps" : "Refresh", action: workspace.loadApps)
                    Button("Choose App…", action: workspace.pickApp)
                }.disabled(!workspace.canWork)
                if workspace.apps == nil {
                    Text("Find installed apps or choose a specific .app package.")
                        .font(.callout).foregroundStyle(theme.muted)
                } else if matches.isEmpty {
                    Text("No matching applications.").foregroundStyle(theme.muted)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(matches) { app in
                            Button { workspace.inspect(app) } label: {
                                Label(app.name, systemImage: "app.dashed")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(PanelButton(theme: theme, accented: workspace.installed?.id == app.id,
                                                    bare: workspace.installed?.id != app.id))
                            .disabled(!workspace.canWork)
                        }
                    }
                }
            }.padding(22).frame(minWidth: 250, idealWidth: 360, maxWidth: 385)
            Rectangle().fill(theme.border).frame(width: 1)
            inspector
        }
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let app = workspace.installed {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(app.name).font(.title2.weight(.semibold))
                            Text(app.bundleID).font(.system(.callout, design: .monospaced)).foregroundStyle(theme.muted)
                        }
                        let removable = Applications.removable(app.path, local: workspace.local)
                        if !removable { Text("This app is available for inspection only.").foregroundStyle(theme.muted) }
                        if let entries = workspace.associated {
                            ForEach(entries) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Toggle(isOn: Binding(get: { workspace.appChecked.contains(item.id) },
                                                             set: { if $0 { workspace.appChecked.insert(item.id) }
                                                                    else { workspace.appChecked.remove(item.id) } })) {
                                            Text(item.kind.title).font(.headline)
                                        }
                                        .toggleStyle(.checkbox)
                                        .disabled(!removable)
                                        .accessibilityIdentifier("appCheck.\(item.kind.rawValue)")
                                        Spacer()
                                        if item.kind.isPersonal {
                                            Text("Personal data").font(.caption).foregroundStyle(theme.muted)
                                        }
                                        Text(formatBytes(item.bytes)).monospaced()
                                    }
                                    PathText(path: item.path).foregroundStyle(theme.muted)
                                    Text(item.kind.effect).font(.callout)
                                    Divider()
                                }
                            }
                            if entries.isEmpty { Text("The selected items were moved.").foregroundStyle(theme.muted) }
                        }
                    } else {
                        Text("Select an application to inspect its package and associated files.")
                            .foregroundStyle(theme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            }
            if let candidates = workspace.associated, !candidates.isEmpty {
                let selection = candidates.filter { workspace.appChecked.contains($0.id) }
                HStack {
                    Text("\(selection.count) selected").foregroundStyle(theme.muted).monospacedDigit()
                    Spacer()
                    Button("Review Uninstall") { workspace.prepare(selection) }
                        .buttonStyle(PanelButton(theme: theme, accented: true))
                        .disabled(selection.isEmpty || !workspace.canWork)
                        .accessibilityIdentifier("reviewApp")
                }
                .padding(19)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SystemView: View {
    let workspace: Workspace
    let theme: Theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("System diagnostics").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Take Reading", action: workspace.diagnose)
                        .buttonStyle(PanelButton(theme: theme, accented: true))
                        .disabled(!workspace.canWork)
                        .accessibilityIdentifier("diagnose")
                }
                if let reading = workspace.system {
                    Text("\(displayDate(reading.date)) · On-demand reading")
                        .font(.system(.callout, design: .monospaced)).foregroundStyle(theme.muted)
                    HStack(alignment: .top, spacing: 10) {
                        metric("Free space", reading.volume.map { formatBytes($0.free) } ?? "Unavailable",
                               "Volume at the time of the reading")
                        metric("Memory pressure", reading.pressure, "System status at the time of the reading")
                        metric("CPU usage", reading.cpu.map { $0.formatted(.percent.precision(.fractionLength(1))) }
                               ?? "Unavailable", "System-wide average over one second")
                    }
                    Divider()
                    if let item = reading.recommendation {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(item.name).font(.headline)
                            PathText(path: item.path).foregroundStyle(theme.muted)
                            Text(item.kind.effect).foregroundStyle(theme.muted)
                            Text("\(formatBytes(item.bytes)) estimated on disk").monospacedDigit()
                            Button("Preview Maintenance") { workspace.prepare([item], maintenance: true) }
                                .buttonStyle(PanelButton(theme: theme, accented: true))
                                .disabled(!workspace.canWork)
                                .accessibilityIdentifier("reviewSystem")
                        }
                    } else {
                        Text("No actions recommended").font(.headline)
                        if let note = reading.note { Text(note).font(.callout).foregroundStyle(theme.muted) }
                    }
                    if let report = workspace.maintenanceReport { Text(report).foregroundStyle(theme.accent) }
                } else {
                    Text("Read free space, memory pressure, and CPU use for the current moment.")
                        .foregroundStyle(theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(26)
        }
    }

    private func metric(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).foregroundStyle(theme.muted)
            Text(value).font(.title2.monospacedDigit().weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(theme.border) }
    }
}


struct LocalModelsView: View {
    let workspace: Workspace
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Downloaded models").font(.headline)
                Spacer()
                if workspace.searchingModels {
                    Button("Cancel Search", action: workspace.cancelModelSearch)
                }
                Button("Choose Folder…", action: workspace.pickModelFolder)
                    .disabled(!workspace.canWork)
                Button {
                    workspace.findModels()
                } label: {
                    Label("Find Models", systemImage: "magnifyingglass")
                }
                .buttonStyle(PanelButton(theme: theme, accented: true))
                .disabled(!workspace.canWork)
                .accessibilityIdentifier("findLocalModels")
            }
            if let inventory = workspace.modelInventory {
                if let folder = inventory.folder {
                    PathText(path: folder.path).foregroundStyle(theme.muted)
                        .lineLimit(1).truncationMode(.middle).help(folder.path)
                }
                if inventory.models.isEmpty {
                    Text("No downloaded models found.").foregroundStyle(theme.muted)
                } else {
                    Text("Estimated on-disk sizes. Models can share files across tags or revisions.")
                        .font(.caption).foregroundStyle(theme.muted)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(inventory.models) { model in
                            modelRow(model)
                        }
                        if !inventory.issues.isEmpty {
                            DisclosureGroup("Locations that could not be read") {
                                ForEach(inventory.issues) { issue in
                                    VStack(alignment: .leading, spacing: 3) {
                                        PathText(path: issue.path)
                                        Text(issue.reason).font(.caption).foregroundStyle(theme.muted)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                            .padding(.vertical, 7)
                        }
                    }
                }
            } else {
                Text("Search the default Ollama, LM Studio, and Hugging Face locations, or choose a folder with GGUF, safetensors, or ONNX files.")
                    .font(.callout).foregroundStyle(theme.muted)
                Spacer()
            }
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func modelRow(_ model: LocalModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "cpu").foregroundStyle(theme.accent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    PathText(path: model.path).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(theme.muted).help(model.path)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(model.source.rawValue).font(.callout).foregroundStyle(theme.muted)
                    .frame(width: 100, alignment: .trailing)
                Text(formatBytes(model.bytes)).font(.system(.callout, design: .monospaced))
                    .frame(width: 84, alignment: .trailing)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.path)])
                } label: {
                    Label("Show in Finder", systemImage: "arrow.up.right.square").labelStyle(.iconOnly)
                }
                .help("Show in Finder")
            }
            .padding(.vertical, 10)
            Divider()
        }
    }
}
