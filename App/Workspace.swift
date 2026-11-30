import AppKit
import Observation
import OSLog
import UniformTypeIdentifiers

enum Section: String, CaseIterable, Identifiable {
    case home = "Home", clean = "Clean", apps = "Apps", system = "System"
    var id: Self { self }
    var icon: String {
        switch self {
        case .home: "house"
        case .clean: "sparkles"
        case .apps: "app.dashed"
        case .system: "gearshape"
        }
    }
}

enum CleanCategory: Hashable {
    case caches, dev, models
}

@MainActor @Observable
final class Workspace {
    let local: LocalPaths
    let store: StateStore
    let launchVolume: Volume?
    private let homeDevice: Int32?
    private let startupRoot: URL
    private var startupVolume: Volume?
    let machine = Host.current().localizedName ?? ProcessInfo.processInfo.hostName

    var section = Section.home
    var saved = SavedState()
    var progress: ScanProgress?
    var scope: Scope?
    var partial: Snapshot?
    var scanMessage: String?
    var storageAnalysisMessage: String?
    var failure: String?
    var busy: String?
    var showScope = false
    var showCommands = false
    var showLog = false
    var records: [OperationRecord] = []
    var operationReport: String?
    var review: Review?
    var checked = Set<String>()
    var focused: String?
    var cleanCategory = CleanCategory.dev
    var modelInventory: ModelInventory?
    var searchingModels = false
    var removed = Set<String>()
    var apps: [InstalledApp]?
    var installed: InstalledApp?
    var associated: [Candidate]?
    var appChecked = Set<String>()
    var system: SystemReading?
    var maintenanceReport: String?

    @ObservationIgnored private var scanTask: Task<Snapshot, Error>?
    @ObservationIgnored private var overviewTask: Task<SystemStorageReport, Error>?
    @ObservationIgnored private var modelSearchTask: Task<ModelInventory, Error>?
    private let logger = Logger(subsystem: "com.walter.lastre", category: "Scan")

    struct Review: Identifiable {
        let id = UUID()
        let items: [ReviewItem]
        let maintenance: Bool
        var bytes: Int64 { items.reduce(0) { $0 + $1.fingerprint.bytes } }
    }

    init(local: LocalPaths, startupRoot: URL? = nil) {
        self.local = local
        store = StateStore(local.state)
        let root = startupRoot ?? SystemStorage.startupRoot(fallback: local.home)
        let volume = try? Volume.read(at: root.path)
        self.startupRoot = root
        startupVolume = volume
        launchVolume = root.path == local.home.path ? volume : try? Volume.read(at: local.home.path)
        homeDevice = (try? statEntry(local.home.path))?.st_dev
        do {
            saved = try store.load()
            scope = saved.scans.last?.scope
        } catch {
            failure = "Could not open scan history. \(error.localizedDescription)"
        }
    }

    var snapshot: Snapshot? { saved.scans.last }
    var storageOverview: SystemStorageReport? { saved.storageOverview }
    var homeVolume: Volume? { startupVolume ?? storageOverview?.volume }
    var darkAppearance: Bool { saved.darkAppearance ?? true }
    var activeVolume: Volume? { snapshot?.volume ?? launchVolume }
    var displayedStorageTotals: StorageTotals {
        var totals = snapshot?.totals ?? StorageTotals()
        totals.add(additionalModelBytes, to: .aiModels)
        return totals
    }
    var additionalModelBytes: Int64 {
        guard let inventory = modelInventory, let device = snapshot?.rootIdentity.device ?? homeDevice else { return 0 }
        var roots: [String] = []
        if let scope = snapshot?.scope {
            roots.append(scope.folder)
            if scope.includeKnownCaches {
                roots += (local.uvCaches + [local.derived, local.xcodeCache]).map(\.path)
                roots += snapshot?.candidates.filter { $0.kind == .appCache }.map(\.path) ?? []
            }
        }
        return inventory.additionalBytes(on: device, outside: roots)
    }
    var canWork: Bool { progress == nil && busy == nil }
    var cleanCandidates: [Candidate] {
        guard let snapshot else { return [] }
        return snapshot.candidates.filter {
            (!$0.kind.isDev || snapshot.verifiedDevCandidates == true)
                && !saved.excluded.contains($0.path) && !removed.contains($0.path)
        }
    }

    func toggleAppearance() {
        var next = saved
        next.darkAppearance = !darkAppearance
        do {
            try store.save(next)
            saved = next
        } catch { failure = error.localizedDescription }
    }

    func chooseScope() {
        guard canWork else { return }
        showScope = true
    }

    func pickFolder(includeKnownCaches: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.directoryURL = local.home
        panel.prompt = "Scan"
        panel.message = "Choose the folder to inspect."
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let scope = Scope(folder: canonicalURL(url).path, includeKnownCaches: includeKnownCaches)
            Task { @MainActor in self?.scan(scope) }
        }
    }

    func scanAgain() {
        if section == .home {
            analyzeStorage()
            return
        }
        guard let scope else { chooseScope(); return }
        scan(scope)
    }

    func scan(_ scope: Scope) {
        guard canWork else { return }
        self.scope = scope
        progress = ScanProgress(path: scope.folder)
        scanMessage = nil
        partial = nil
        logger.info("Manual scan started")
        let (stream, continuation) = AsyncStream.makeStream(
            of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1)
        )
        let local = local
        let models = Set(modelInventory?.files.map(\.identity) ?? [])
        let task = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            return try Scanner.scan(scope, local: local, modelFiles: models) { continuation.yield($0) }
        }
        scanTask = task
        Task {
            for await value in stream { progress = value }
            defer { progress = nil; scanTask = nil }
            do {
                let result = try await task.value
                try Task.checkCancellation()
                guard scanTask?.isCancelled == false else { throw CancellationError() }
                if result.issueCount == 0 {
                    var next = saved
                    next.scans = Array((next.scans + [result]).suffix(24))
                    try store.save(next)
                    saved = next
                    removed = []
                    checked = []
                    focused = nil
                    scanMessage = "Scan complete · \(fileCount(result.files)) · \(result.seconds.formatted(.number.precision(.fractionLength(2)))) s"
                } else {
                    partial = result
                    scanMessage = "Partial scan · \(result.issueCount.formatted()) issues · last completed scan kept"
                }
            } catch is CancellationError {
                scanMessage = snapshot == nil ? "Scan canceled" : "Scan canceled · last completed scan kept"
            } catch DiskError.access(let path, let code) where code == EACCES || code == EPERM {
                failure = "Access denied · \(path)"
                scanMessage = "Access denied · scan history kept"
            } catch {
                failure = error.localizedDescription
                scanMessage = "Scan could not be saved · scan history kept"
            }
        }
    }

    func analyzeStorage() {
        guard canWork else { return }
        storageAnalysisMessage = nil
        progress = ScanProgress(path: "Startup disk")
        let local = local
        let root = startupRoot
        let (stream, continuation) = AsyncStream.makeStream(
            of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1)
        )
        let task = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            return try SystemStorage.analyze(root: root, local: local) { continuation.yield($0) }
        }
        overviewTask = task
        Task {
            for await value in stream { progress = value }
            defer { progress = nil; overviewTask = nil }
            do {
                let report = try await task.value
                guard !task.isCancelled else { throw CancellationError() }
                var next = saved
                next.storageOverview = report
                try store.save(next)
                startupVolume = report.volume
                saved = next
            } catch is CancellationError {
                storageAnalysisMessage = "Storage analysis canceled."
            } catch {
                storageAnalysisMessage = "Could not analyze the startup disk."
                failure = error.localizedDescription
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        overviewTask?.cancel()
    }

    func exclude(_ candidate: Candidate) {
        guard canWork else { return }
        var next = saved
        next.excluded.insert(candidate.path)
        do {
            try store.save(next)
            saved = next
            checked.remove(candidate.id)
            if focused == candidate.id { focused = nil }
        } catch { failure = error.localizedDescription }
    }

    func restoreExclusion(_ path: String) {
        var next = saved
        next.excluded.remove(path)
        do {
            try store.save(next)
            saved = next
        } catch { failure = error.localizedDescription }
    }

    func prepare(_ candidates: [Candidate], maintenance: Bool = false) {
        guard canWork, !candidates.isEmpty else { return }
        busy = "Checking paths and sizes…"
        let operations = FileOperations(local: local, store: store)
        Task {
            defer { busy = nil }
            do {
                let items = try await Task.detached(priority: .userInitiated) { try operations.review(candidates) }.value
                review = Review(items: items, maintenance: maintenance)
            } catch { failure = error.localizedDescription }
        }
    }

    func confirm(_ selection: Review) {
        guard canWork, review?.id == selection.id else { return }
        review = nil
        busy = "Validating and moving to Trash…"
        let operations = FileOperations(local: local, store: store)
        let local = local
        let path = snapshot?.scope.folder ?? local.home.path
        Task {
            defer { busy = nil }
            do {
                let (result, before, after) = try await Task.detached(priority: .userInitiated) {
                    let candidate = selection.items[0].candidate
                    let volumePath = candidate.url.deletingLastPathComponent().path
                    let sameVolume = selection.items.allSatisfy {
                        $0.candidate.identity.device == candidate.identity.device
                    }
                    let before = sameVolume ? try? Volume.read(at: volumePath) : nil
                    let result = try operations.trash(selection.items)
                    let after = sameVolume ? try? Volume.read(at: volumePath) : nil
                    return (result, before, after)
                }.value
                let moved = result.filter(\.trashed)
                removed.formUnion(moved.map(\.path))
                checked.subtract(moved.map(\.path))
                appChecked.subtract(moved.map(\.path))
                associated?.removeAll { removed.contains($0.path) }
                if let installed, removed.contains(installed.path) {
                    apps?.removeAll { $0.path == installed.path }
                    self.installed = nil
                    associated = nil
                    appChecked = []
                }
                let sent = moved.reduce(Int64(0)) { $0 + $1.bytes }
                let delta = before.flatMap { before in after.map { $0.free - before.free } }
                operationReport = "\(moved.count) moved to Trash · \(formatBytes(sent)) estimated on disk"
                    + (delta.map { " · Observed change in free space \(formatDelta($0))" } ?? "")
                showOperationLog()
                if selection.maintenance {
                    let reading = try await Task.detached { try await Diagnostics.read(path: path, local: local) }.value
                    system = reading
                    let target = selection.items[0].candidate.path
                    do {
                        _ = try statEntry(target)
                        maintenanceReport = "After maintenance · The original path still exists."
                    } catch DiskError.access(_, let code) where code == ENOENT {
                        maintenanceReport = "After maintenance · The original path no longer exists."
                    } catch {
                        maintenanceReport = "After maintenance · \(error.localizedDescription)"
                    }
                }
            } catch {
                failure = error.localizedDescription
                showOperationLog()
            }
        }
    }

    func showOperationLog() {
        do { records = try store.records() }
        catch { failure = error.localizedDescription }
        showLog = true
    }

    func findModels(in folder: URL? = nil) {
        guard canWork else { return }
        busy = "Finding local models…"
        searchingModels = true
        let home = local.home
        let task = Task.detached(priority: .userInitiated) {
            try LocalModels.discover(home: home, folder: folder)
        }
        modelSearchTask = task
        Task {
            defer {
                modelSearchTask = nil
                searchingModels = false
                busy = nil
            }
            do {
                let result = try await task.value
                if !task.isCancelled { modelInventory = result }
            } catch is CancellationError {
                // Keep the last completed inventory.
            } catch { failure = error.localizedDescription }
        }
    }

    func cancelModelSearch() { modelSearchTask?.cancel() }

    func pickModelFolder() {
        guard canWork else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.directoryURL = modelInventory?.folder ?? local.home
        panel.prompt = "Find Models"
        panel.message = "Choose a folder that contains model files."
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let folder = canonicalURL(url)
            Task { @MainActor in self?.findModels(in: folder) }
        }
    }

    func loadApps() {
        guard canWork else { return }
        busy = "Finding applications…"
        let local = local
        Task {
            apps = await Task.detached { Applications.list(local: local) }.value
            busy = nil
        }
    }

    func pickApp() {
        guard canWork else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = "Inspect"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let path = canonicalURL(url).path
            Task { @MainActor in
                do { self?.inspect(try Applications.bundle(at: path)) }
                catch { self?.failure = error.localizedDescription }
            }
        }
    }

    func inspect(_ app: InstalledApp) {
        guard canWork else { return }
        installed = app
        associated = nil
        appChecked = []
        busy = "Inspecting application…"
        let local = local
        Task {
            defer { busy = nil }
            do {
                let candidates = try await Task.detached { try Applications.inspect(app, local: local) }.value
                associated = candidates
                if Applications.removable(app.path, local: local) { appChecked = [app.path] }
            } catch { failure = error.localizedDescription }
        }
    }

    func diagnose() {
        guard canWork else { return }
        busy = "Taking a reading…"
        maintenanceReport = nil
        let local = local
        let path = snapshot?.scope.folder ?? local.home.path
        Task {
            defer { busy = nil }
            do { system = try await Task.detached { try await Diagnostics.read(path: path, local: local) }.value }
            catch { failure = error.localizedDescription }
        }
    }
}

func fileCount(_ count: Int) -> String {
    "\(count.formatted()) \(count == 1 ? "file" : "files")"
}

func displayDate(_ date: Date) -> String {
    date.formatted(.dateTime.month(.abbreviated).day().year().hour().minute().second()
        .locale(Locale(identifier: "en_US")))
}

func formatBytes(_ value: Int64) -> String {
    guard value != 0 else { return "0 B" }
    let formatter = ByteCountFormatter()
    formatter.countStyle = .decimal
    formatter.includesActualByteCount = false
    return formatter.string(fromByteCount: value)
}

func formatDelta(_ value: Int64) -> String {
    if value == 0 { return "0 B" }
    return (value > 0 ? "+" : "−") + formatBytes(abs(value))
}
