import Foundation
import Darwin

enum Eligibility {
    static func folder(_ path: String, local: LocalPaths) throws -> stat {
        let info = try realEntry(path)
        let temp = canonicalURL(files.temporaryDirectory).path
        let userLibrary = local.home.appendingPathComponent("Library").path
        let trash = local.home.appendingPathComponent(".Trash").path
        let external = path.split(separator: "/").first == "Volumes" && path.split(separator: "/").count > 2
        let temporary = path != temp && isInside(path, temp)
        let normal = isInside(path, local.home.path)
            && !isInside(path, userLibrary) && !isInside(path, trash)
        guard path != "/", info.isDirectory, info.st_uid == getuid(),
              path.split(separator: "/").allSatisfy({ mayDescend(String($0)) }),
              !isInside(path, local.state.path), temporary || external || normal else {
            throw DiskError.ineligible(path)
        }
        return info
    }

    static func realEntry(_ path: String) throws -> stat {
        let components = path.split(separator: "/")
        guard path == "/" + components.joined(separator: "/"),
              !components.contains("."), !components.contains("..") else {
            throw DiskError.ineligible(path)
        }
        var prefix = ""
        var entry = try statEntry("/")
        for component in components {
            guard entry.isDirectory else { throw DiskError.ineligible(path) }
            prefix += "/" + component
            entry = try statEntry(prefix)
            guard entry.isDirectory || entry.isRegular else { throw DiskError.ineligible(prefix) }
        }
        return entry
    }

    static func projectKind(_ path: String, device: Int32) -> CandidateKind? {
        switch (path as NSString).lastPathComponent {
        case "node_modules":
            let manifest = (path as NSString).deletingLastPathComponent + "/package.json"
            guard let data = projectMarker(manifest, device: device, limit: 1_048_576),
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
            return .node
        case ".venv":
            guard let data = projectMarker(path + "/pyvenv.cfg", device: device, limit: 65_536),
                  let config = String(data: data, encoding: .utf8),
                  config.split(whereSeparator: \.isNewline).contains(where: { line in
                      let field = line.split(separator: "=", maxSplits: 1)
                      return field.count == 2 && field[0].trimmingCharacters(in: .whitespaces) == "home"
                          && !field[1].trimmingCharacters(in: .whitespaces).isEmpty
                  }) else { return nil }
            return .venv
        default:
            return nil
        }
    }

    private static func projectMarker(_ path: String, device: Int32, limit: Int) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.isRegular, info.st_dev == device, info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    static func hasUVTag(_ path: String) -> Bool {
        let tag = URL(fileURLWithPath: path).appendingPathComponent("CACHEDIR.TAG")
        guard let info = try? realEntry(tag.path), info.isRegular, info.st_size <= 4_096,
              let handle = try? FileHandle(forReadingFrom: tag) else { return false }
        defer { try? handle.close() }
        let prefix = try? handle.read(upToCount: 43)
        return prefix.flatMap { String(data: $0, encoding: .ascii) } == "Signature: 8a477f597d28d172789f06886806bc55"
    }

    static func isKnown(_ path: String, kind: CandidateKind, local: LocalPaths) -> Bool {
        switch kind {
        case .uv: local.uvCaches.contains { $0.path == path } && hasUVTag(path)
        case .derived: path == local.derived.path
        case .xcodeCache: path == local.xcodeCache.path
        case .staleModules: path == local.staleModules.path
        default: false
        }
    }

    static func mayDescend(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return ![".git", ".trash", ".trashes", ".spotlight-v100", ".fseventsd", ".documentrevisions-v100"]
            .contains(name)
    }
}

enum Scanner {
    private static let projectMarkers = ["package.json", "pyproject.toml", "Cargo.toml", "go.mod", "Package.swift", ".git"]

    static func scan(_ scope: Scope, local: LocalPaths, modelFiles: Set<Identity> = [],
                     progress: (ScanProgress) -> Void) throws -> Snapshot {
        try Task.checkCancellation()
        let started = ProcessInfo.processInfo.systemUptime
        let scopeInfo = try Eligibility.folder(scope.folder, local: local)
        var totals = StorageTotals()
        var candidates: [Candidate] = []
        var issues: [ScanIssue] = []
        var issueCount = 0
        var status = ScanProgress()
        var lastUpdate = started
        var linkedFiles = Set<Identity>()
        let downloads = local.downloads.path

        func record(_ path: String, _ reason: String) {
            issueCount += 1
            if issues.count < 100 { issues.append(.init(path: path, reason: reason)) }
        }

        let owners = scope.includeKnownCaches ? Applications.cacheOwners(local: local) : [:]
        let known: [(URL, CandidateKind)] = scope.includeKnownCaches
            ? local.uvCaches.map { ($0, .uv) } + [(local.derived, .derived), (local.xcodeCache, .xcodeCache)]
                + owners.keys.sorted().map { (URL(fileURLWithPath: $0), .appCache) }
            : []
        var activeKnown: [(String, CandidateKind, stat)] = []
        for (url, kind) in known {
            do {
                let info = try Eligibility.realEntry(url.path)
                if info.isDirectory, info.st_uid == getuid(),
                   owners[url.path] != nil || Eligibility.isKnown(url.path, kind: kind, local: local) {
                    activeKnown.append((url.path, kind, info))
                }
            } catch DiskError.access(_, let code) where code == ENOENT {
                continue
            } catch DiskError.ineligible {
                continue
            } catch {
                record(url.path, error.localizedDescription)
            }
        }

        func scanTree(_ root: String, info: stat, kind: CandidateKind?, skip: Set<String>) throws {
            var pending: (path: String, kind: CandidateKind, identity: Identity, bytes: Int64)?
            var app: String?
            var project: String?
            let owner = kind == .appCache ? owners[root] : nil
            let anchor = owner == nil ? root : local.home.path
            let anchorIdentity = owner == nil ? Identity(info) : Identity(try Eligibility.realEntry(anchor))

            func finishCandidate() {
                guard let item = pending else { return }
                let name = owner?.name ?? (kind == nil
                    ? URL(fileURLWithPath: item.path).deletingLastPathComponent().lastPathComponent + " / " + item.kind.title
                    : item.kind.title)
                candidates.append(.init(path: item.path, name: name, kind: item.kind, bytes: item.bytes,
                                        identity: item.identity, anchor: anchor, anchorIdentity: anchorIdentity,
                                        bundleID: owner?.bundleID, appPath: owner?.path, appIdentity: owner?.identity))
                pending = nil
            }

            status.path = root
            progress(status)
            try walk(root, info: info, skip: skip, onIssue: record) { path, entry in
                if let active = pending, !isInside(path, active.path) { finishCandidate() }
                if let active = app, !isInside(path, active) { app = nil }
                if let active = project, !isInside(path, active) { project = nil }

                if kind != nil && pending == nil, let kind {
                    pending = (path, kind, Identity(entry), 0)
                } else if kind == nil && app == nil && pending == nil && entry.isDirectory {
                    if path != root, entry.st_uid == getuid(),
                       let detected = Eligibility.projectKind(path, device: entry.st_dev) {
                        pending = (path, detected, Identity(entry), 0)
                    } else if path.lowercased().hasSuffix(".app") {
                        app = path
                    } else if project == nil && isProjectFolder(path, device: entry.st_dev) {
                        project = path
                    }
                }
                let group: StorageGroup
                if kind != nil { group = .caches }
                else if isInside(path, downloads) { group = .downloads }
                else if app != nil { group = .apps }
                else if entry.isRegular && (LocalModels.isWeightFile(path)
                         || (!modelFiles.isEmpty && modelFiles.contains(Identity(entry)))) { group = .aiModels }
                else if pending != nil || project != nil { group = .projects }
                else { group = .other }

                if entry.isRegular { status.files += 1 }
                let unique = !entry.isRegular || entry.st_nlink <= 1 || linkedFiles.insert(Identity(entry)).inserted
                if unique {
                    status.bytes += entry.allocated
                    if entry.st_dev == scopeInfo.st_dev { totals.add(entry.allocated, to: group) }
                    if pending != nil { pending?.bytes += entry.allocated }
                }
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastUpdate >= 0.12 {
                    lastUpdate = now
                    status.path = path
                    progress(status)
                }
            }
            finishCandidate()
        }

        let external = activeKnown.filter { !isInside(scope.folder, $0.0) }
        let privateFolders = [local.home.appendingPathComponent("Library").path, local.state.path]
        try scanTree(scope.folder, info: scopeInfo, kind: nil, skip: Set(external.map { $0.0 } + privateFolders))
        for (path, kind, info) in external {
            try scanTree(path, info: info, kind: kind, skip: [])
        }
        try Task.checkCancellation()
        if (try? Identity(Eligibility.realEntry(scope.folder))) != Identity(scopeInfo) {
            record(scope.folder, "The folder changed during the scan.")
        }
        let volume = try Volume.read(at: scope.folder)
        progress(status)
        return Snapshot(scope: scope, rootIdentity: Identity(scopeInfo), volume: volume, totals: totals,
                        candidates: candidates, files: status.files,
                        seconds: ProcessInfo.processInfo.systemUptime - started,
                        issues: issues, issueCount: issueCount, verifiedDevCandidates: true)
    }

    private static func isProjectFolder(_ path: String, device: Int32) -> Bool {
        projectMarkers.contains { name in
            guard let marker = try? statEntry(path + "/" + name), marker.st_dev == device else { return false }
            return marker.isRegular || (name == ".git" && marker.isDirectory)
        }
    }

    static func walk(_ root: String, info: stat, skip: Set<String> = [], inspectAll: Bool = false,
                     onIssue: @escaping (String, String) -> Void,
                     visit: (String, stat) throws -> Void) throws {
        try Task.checkCancellation()
        if info.isRegular {
            try visit(root, info)
            return
        }
        let url = URL(fileURLWithPath: root, isDirectory: true)
        guard let entries = files.enumerator(at: url, includingPropertiesForKeys: [], options: [],
                                             errorHandler: { url, error in
            onIssue(url.path, error.localizedDescription)
            return true
        }) else { throw DiskError.access(root, EACCES) }
        try visit(root, info)
        for case let child as URL in entries {
            try Task.checkCancellation()
            let path = child.path
            let entry: stat
            do {
                entry = try statEntry(path)
            } catch {
                onIssue(path, error.localizedDescription)
                continue
            }
            if entry.st_dev != info.st_dev {
                if entry.isDirectory { entries.skipDescendants() }
                if inspectAll { onIssue(path, "Volume boundary") }
                continue
            }
            if !inspectAll && (skip.contains(path) || !Eligibility.mayDescend(path)) {
                if entry.isDirectory { entries.skipDescendants() }
                continue
            }
            guard inspectAll || entry.isRegular || entry.isDirectory else { continue }
            try visit(path, entry)
        }
    }

    struct Fingerprint: Equatable, Sendable {
        var bytes: Int64 = 0
        var hash = 0
        var count = 0
        var newest = Date.distantPast
    }

    static func fingerprint(_ path: String, info: stat) throws -> Fingerprint {
        var result = Fingerprint()
        var firstIssue: String?
        var linked = Set<Identity>()
        try walk(path, info: info, inspectAll: true, onIssue: { path, _ in
            if firstIssue == nil { firstIssue = path }
        }) { path, info in
            let identity = Identity(info)
            if !info.isRegular || info.st_nlink <= 1 || linked.insert(identity).inserted {
                result.bytes += info.allocated
            }
            result.count += 1
            result.newest = max(result.newest, info.modified)
            var hasher = Hasher()
            hasher.combine(path)
            hasher.combine(identity)
            hasher.combine(info.st_size)
            hasher.combine(info.st_mode)
            hasher.combine(info.st_mtimespec.tv_sec)
            hasher.combine(info.st_mtimespec.tv_nsec)
            hasher.combine(info.st_ctimespec.tv_sec)
            hasher.combine(info.st_ctimespec.tv_nsec)
            result.hash ^= hasher.finalize()
        }
        if let firstIssue { throw DiskError.access(firstIssue, EACCES) }
        let final = try Eligibility.realEntry(path)
        guard Identity(final) == Identity(info), final.hasSameTimes(as: info) else { throw DiskError.changed(path) }
        return result
    }
}
