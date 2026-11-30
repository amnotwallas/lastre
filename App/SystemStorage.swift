import Foundation
import Darwin

struct StorageLocation: Codable, Identifiable, Sendable {
    let category: StorageGroup
    let path: String
    let bytes: Int64
    var name: String? = nil
    var id: String { "\(category.rawValue):\(path)" }
}

struct SystemStorageReport: Codable, Sendable {
    var id = UUID()
    var date = Date()
    let volume: Volume
    let totals: StorageTotals
    let files: Int
    let issues: [ScanIssue]
    let issueCount: Int
    var locations: [StorageLocation]? = nil
    var userCacheFolders: [StorageLocation]? = nil

    var hasDownloads: Bool { locations?.contains { $0.category == .downloads } == true }
}

enum SystemStorage {
    static func startupRoot(fallback: URL) -> URL {
        let data = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
        return (try? statEntry(data.path))?.isDirectory == true ? data : fallback
    }

    static func analyze(root: URL, local: LocalPaths, progress: (ScanProgress) -> Void) throws -> SystemStorageReport {
        let device = try Eligibility.realEntry(root.path).st_dev
        var measured = StorageTotals()
        var status = ScanProgress(path: "Local model stores")
        var issues: [ScanIssue] = []
        var issueCount = 0

        func record(_ path: String, _ reason: String) {
            issueCount += 1
            if issues.count < 40 { issues.append(ScanIssue(path: path, reason: reason)) }
        }

        try Task.checkCancellation()
        progress(status)
        let inventory = try LocalModels.discover(home: local.home)
        for issue in inventory.issues { record(issue.path, issue.reason) }
        let models = inventory.files.filter { $0.identity.device == device }
        let modelBytes = models.reduce(0) { $0 + $1.bytes }
        measured.add(modelBytes, to: .aiModels)
        status.files = models.count
        status.bytes = modelBytes
        var locations = LocalModels.defaultLocations(home: local.home).compactMap { folder, _ -> StorageLocation? in
            let contained = models.filter { isInside($0.path, folder.path) }
            guard !contained.isEmpty else { return nil }
            return StorageLocation(category: .aiModels, path: folder.path, bytes: contained.reduce(0) { $0 + $1.bytes })
        }
        let modelIDs = Set(models.map(\.identity))
        var hardLinks = Set<Identity>()
        var visited: [String] = []
        var visitedRoots = Set<Identity>()

        let systemApps = root.path == "/System/Volumes/Data" ? URL(fileURLWithPath: "/System/Applications")
            : root.appendingPathComponent("System/Applications")
        let apps = [root.appendingPathComponent("Applications"), local.home.appendingPathComponent("Applications"), systemApps]
        let caches = [root.appendingPathComponent("Library/Caches"), local.userCaches, local.derived]
            + local.uvCaches.filter { Eligibility.hasUVTag($0.path) }
        let projects = ["Projects", "Developer", "Code", "src", "GitHub", "Github", "Desktop/GitHub", "Desktop/Github"]
            .map { local.home.appendingPathComponent($0) }
        let media = ["Music", "Movies", "Public"].map { local.home.appendingPathComponent($0) }
        let sources: [(StorageGroup, [URL])] = [(.apps, apps), (.caches, caches), (.projects, projects),
                                                 (.other, media), (.downloads, [local.downloads])]
        var lastUpdate = ProcessInfo.processInfo.systemUptime
        var userCacheFolders: [StorageLocation]?

        for (group, folders) in sources {
            for folder in folders {
                try Task.checkCancellation()
                let path = folder.path
                guard !visited.contains(where: { isInside(path, $0) }) else { continue }
                let info: stat
                do {
                    info = try Eligibility.realEntry(path)
                } catch DiskError.access(_, let code) where code == ENOENT {
                    continue
                } catch {
                    record(path, error.localizedDescription)
                    continue
                }
                guard info.isDirectory, info.st_dev == device,
                      visitedRoots.insert(Identity(info)).inserted else { continue }
                var byCategory: [StorageGroup: Int64] = [group: 0]
                let isUserCaches = path == local.userCaches.path
                var cacheBytesByFolder: [String: Int64] = [:]
                var rootReadFailed = false
                status.path = path
                progress(status)
                do {
                    try Scanner.walk(path, info: info, skip: Set(visited + [local.state.path]), onIssue: { failed, reason in
                        if failed == path { rootReadFailed = true }
                        record(failed, reason)
                    }) { file, entry in
                        if entry.isRegular {
                            let identity = Identity(entry)
                            guard !modelIDs.contains(identity),
                                  entry.st_nlink <= 1 || hardLinks.insert(identity).inserted else { return }
                            status.files += 1
                        }
                        let category = (group == .projects || group == .other) && entry.isRegular
                            && LocalModels.isWeightFile(file) ? .aiModels : group
                        measured.add(entry.allocated, to: category)
                        byCategory[category, default: 0] += entry.allocated
                        if isUserCaches, file != path {
                            let relative = file.dropFirst(path.count + 1).split(separator: "/", maxSplits: 1)
                            if let folder = relative.first {
                                let key = path + "/" + folder
                                if (relative.count == 1 && entry.isDirectory) || cacheBytesByFolder[key] != nil {
                                    cacheBytesByFolder[key, default: 0] += entry.allocated
                                }
                            }
                        }
                        status.bytes += entry.allocated
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - lastUpdate >= 0.12 {
                            status.path = path
                            progress(status)
                            lastUpdate = now
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    rootReadFailed = true
                    record(path, error.localizedDescription)
                }
                if !rootReadFailed {
                    locations += byCategory.map { StorageLocation(category: $0.key, path: path, bytes: $0.value) }
                    if isUserCaches {
                        let owners = Applications.cacheOwners(local: local)
                        userCacheFolders = cacheBytesByFolder.filter { $0.value > 0 }.map {
                            StorageLocation(category: .caches, path: $0.key, bytes: $0.value, name: owners[$0.key]?.name)
                        }.sorted { $0.bytes == $1.bytes ? $0.path < $1.path : $0.bytes > $1.bytes }
                    }
                }
                visited.append(path)
            }
        }

        try Task.checkCancellation()
        progress(status)
        return SystemStorageReport(volume: try Volume.read(at: root.path), totals: measured, files: status.files,
                                   issues: issues, issueCount: issueCount, locations: locations,
                                   userCacheFolders: userCacheFolders)
    }
}
