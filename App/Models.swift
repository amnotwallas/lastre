import Foundation
import Darwin

var files: FileManager { FileManager.default }

enum CandidateKind: String, Codable, Sendable {
    case node, venv, uv, derived, xcodeCache, app, appCache, appData, preferences, staleModules

    var title: String {
        switch self {
        case .node: "node_modules"
        case .venv: ".venv"
        case .uv: "Shared uv cache"
        case .derived: "Xcode DerivedData"
        case .xcodeCache: "Xcode cache"
        case .app: "Application"
        case .appCache: "Application cache"
        case .appData: "Application Support"
        case .preferences: "Preferences"
        case .staleModules: "Xcode module cache"
        }
    }

    var effect: String {
        switch self {
        case .node: "Reinstall dependencies with the project package manager. Local edits inside node_modules will be removed."
        case .venv: "Recreate the environment and reinstall its packages. Changes stored inside the environment will be removed."
        case .uv: "uv will download or rebuild packages. Environments linked to the cache may need to be reinstalled."
        case .derived: "Xcode will rebuild and index projects. Local build and test results in this folder will be removed."
        case .xcodeCache: "Xcode will recreate temporary files and may download resources again."
        case .app: "Moves the application bundle to the Trash."
        case .appCache: "The app will recreate cache files and may download resources again."
        case .appData: "May contain local data and app settings."
        case .preferences: "Moves local preferences. The app may return to its default settings."
        case .staleModules: "Xcode rebuilds this cache as needed. Eligible when Xcode is closed and every item is more than 30 days old."
        }
    }

    var isPersonal: Bool { self == .appData || self == .preferences }
    var isDev: Bool { self == .node || self == .venv }
}

struct Scope: Codable, Equatable, Sendable {
    let folder: String
    let includeKnownCaches: Bool
}

struct Identity: Codable, Hashable, Sendable {
    let device: Int32
    let inode: UInt64
    let born: Int
    let bornNanos: Int

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        born = info.st_birthtimespec.tv_sec
        bornNanos = info.st_birthtimespec.tv_nsec
    }
}

struct Candidate: Codable, Identifiable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let kind: CandidateKind
    let bytes: Int64
    let identity: Identity
    let anchor: String
    let anchorIdentity: Identity
    var bundleID: String? = nil
    var appPath: String? = nil
    var appIdentity: Identity? = nil

    var url: URL { URL(fileURLWithPath: path) }
}

enum StorageGroup: Int, CaseIterable, Codable, Identifiable, Sendable {
    case apps, projects, caches, other, unclassified, free, aiModels, downloads

    static let chartOrder: [Self] = [.apps, .projects, .caches, .aiModels, .downloads, .other, .unclassified, .free]

    var id: Self { self }
    var isClassified: Bool { self != .unclassified && self != .free }
    var title: String {
        switch self {
        case .apps: "Apps"
        case .projects: "Projects"
        case .caches: "Caches"
        case .aiModels: "AI Models"
        case .downloads: "Downloads"
        case .other: "Other"
        case .unclassified: "Unclassified"
        case .free: "Free"
        }
    }
    var icon: String {
        switch self {
        case .apps: "app.dashed"
        case .projects: "folder.fill"
        case .caches: "square.3.layers.3d"
        case .aiModels: "cpu"
        case .downloads: "arrow.down.circle"
        case .other: "shippingbox.fill"
        case .unclassified: "circle.dotted"
        case .free: "circle"
        }
    }
}

struct StorageTotals: Codable, Sendable {
    private var bytes: [Int64] = Array(repeating: 0, count: StorageGroup.allCases.count)

    mutating func add(_ value: Int64, to group: StorageGroup) {
        if !bytes.indices.contains(group.rawValue) {
            bytes.append(contentsOf: repeatElement(0, count: group.rawValue + 1 - bytes.count))
        }
        bytes[group.rawValue] += value
    }

    var classifiedSegments: [Int64] {
        StorageGroup.allCases.map { group in
            group.isClassified && bytes.indices.contains(group.rawValue) ? bytes[group.rawValue] : 0
        }
    }

    func segments(used: Int64, free: Int64) -> [Int64] {
        let used = max(0, used)
        var parts = classifiedSegments
        let classified = parts.reduce(0, +)
        if classified > used {
            parts = parts.map { min(used, Int64(Double($0) / Double(classified) * Double(used))) }
        }
        parts[StorageGroup.unclassified.rawValue] = max(0, used - parts.reduce(0, +))
        parts[StorageGroup.free.rawValue] = max(0, free)
        return parts
    }
}

struct StorageMapLayout {
    struct Slice {
        let category: StorageGroup
        let span: Range<Double>
        var share: Double { span.upperBound - span.lowerBound }
    }

    struct Marker: Identifiable {
        let category: StorageGroup
        let x: Double
        let y: Double
        var id: StorageGroup { category }
    }

    static let cellWidth = 6.8
    let slices: [Slice]

    init(values: [Int64]) {
        let total = Double(max(1, values.reduce(0, +)))
        var position: Int64 = 0
        slices = StorageGroup.chartOrder.compactMap { group in
            let value = values[group.rawValue]
            guard value > 0 else { return nil }
            let start = Double(position) / total
            position += value
            return Slice(category: group, span: start..<(Double(position) / total))
        }
    }

    func category(at fraction: Double) -> StorageGroup? {
        if fraction >= 1 { return slices.last?.category }
        return slices.first { $0.span.contains(fraction) }?.category
    }

    func markers(width: Double) -> [Marker] {
        guard width > 0 else { return [] }
        var lastXByLane: [Double] = []
        return slices.filter { $0.share * width < Self.cellWidth }.map { slice in
            let midpoint = (slice.span.lowerBound + slice.span.upperBound) / 2 * width
            let x = max(4, min(width - 4, midpoint))
            let lane = lastXByLane.firstIndex { x - $0 >= 12 } ?? lastXByLane.count
            if lane == lastXByLane.count { lastXByLane.append(x) }
            else { lastXByLane[lane] = x }
            return Marker(category: slice.category, x: x, y: Double(9 + lane * 12))
        }
    }

    func category(x: Double, y: Double, width: Double) -> StorageGroup? {
        guard width > 0 else { return nil }
        let nearest = markers(width: width)
            .filter { abs($0.x - x) <= 9 && abs($0.y - y) <= 7 }
            .min { abs($0.x - x) + abs($0.y - y) < abs($1.x - x) + abs($1.y - y) }
        return nearest?.category ?? category(at: x / width)
    }
}

struct Volume: Codable, Sendable {
    let capacity: Int64
    let free: Int64
    var used: Int64 { capacity - free }

    static func read(at path: String) throws -> Self {
        var info = statfs()
        guard statfs(path, &info) == 0 else { throw DiskError.access(path, errno) }
        let block = Int64(info.f_bsize)
        let capacity = Int64(clamping: info.f_blocks) * block
        let free = min(capacity, Int64(clamping: info.f_bfree) * block)
        return .init(capacity: capacity, free: free)
    }
}

struct ScanProgress: Sendable {
    var files = 0
    var bytes: Int64 = 0
    var path = ""
}

struct ScanIssue: Codable, Identifiable, Sendable {
    let path: String
    let reason: String
    var id: String { path + reason }
}

struct Snapshot: Codable, Identifiable, Sendable {
    var id = UUID()
    var date = Date()
    let scope: Scope
    let rootIdentity: Identity
    let volume: Volume
    let totals: StorageTotals
    let candidates: [Candidate]
    let files: Int
    let seconds: Double
    let issues: [ScanIssue]
    let issueCount: Int
    var verifiedDevCandidates: Bool? = nil
}

enum History {
    struct Entry: Identifiable {
        let id: UUID
        let date: Date
        let bytes: Int64
        let delta: Int64?
    }

    static func entries(for candidate: Candidate, in scans: [Snapshot], current: Snapshot) -> [Entry] {
        var previous: Candidate?
        return scans.filter {
            $0.scope == current.scope && $0.rootIdentity == current.rootIdentity
        }.compactMap { scan in
            let match = scan.candidates.first {
                $0.path == candidate.path && $0.kind == candidate.kind && $0.identity == candidate.identity
            }
            defer { previous = match }
            guard let match else { return nil }
            return Entry(id: scan.id, date: scan.date, bytes: match.bytes,
                         delta: previous.map { match.bytes - $0.bytes })
        }
    }
}

struct LocalPaths: Sendable {
    let home: URL
    let state: URL

    var downloads: URL { home.appendingPathComponent("Downloads") }
    var userCaches: URL { home.appendingPathComponent("Library/Caches") }
    var xcodeCache: URL { userCaches.appendingPathComponent("com.apple.dt.Xcode") }
    var derived: URL { home.appendingPathComponent("Library/Developer/Xcode/DerivedData") }
    var staleModules: URL { derived.appendingPathComponent("ModuleCache.noindex") }
    var uvCaches: [URL] {
        [home.appendingPathComponent(".cache/uv"), home.appendingPathComponent("Library/Caches/uv")]
    }

    static var standard: Self {
        let home = files.homeDirectoryForCurrentUser
        let id = Bundle.main.bundleIdentifier ?? "com.walter.lastre"
        return Self(home: home, state: home.appendingPathComponent("Library/Application Support/\(id)"))
    }
}

enum DiskError: LocalizedError {
    case access(String, Int32)
    case ineligible(String)
    case changed(String)
    case running(String)
    case overlap
    case journal(String)

    var errorDescription: String? {
        switch self {
        case let .access(path, code): "\(path) · \(String(cString: strerror(code)))"
        case let .ineligible(path): "Path is outside the allowed scope or ineligible · \(path)"
        case let .changed(path): "The item changed. Refresh the results and review it again · \(path)"
        case let .running(app): "Close \(app) before continuing."
        case .overlap: "The selection includes nested items. Review one item from each group."
        case let .journal(reason): "Could not save the operation log · \(reason)"
        }
    }
}

func isInside(_ path: String, _ root: String) -> Bool {
    path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
}

func statEntry(_ path: String) throws -> stat {
    var info = stat()
    guard lstat(path, &info) == 0 else { throw DiskError.access(path, errno) }
    return info
}

extension stat {
    var isDirectory: Bool { (st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) }
    var isRegular: Bool { (st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) }
    var allocated: Int64 { max(0, st_blocks) * 512 }
    func hasSameTimes(as other: stat) -> Bool {
        st_mtimespec.tv_sec == other.st_mtimespec.tv_sec && st_mtimespec.tv_nsec == other.st_mtimespec.tv_nsec
            && st_ctimespec.tv_sec == other.st_ctimespec.tv_sec && st_ctimespec.tv_nsec == other.st_ctimespec.tv_nsec
    }

    var modified: Date {
        Date(timeIntervalSince1970: Double(st_mtimespec.tv_sec) + Double(st_mtimespec.tv_nsec) / 1e9)
    }
}

func canonicalURL(_ url: URL) -> URL {
    guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
}
