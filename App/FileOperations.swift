import AppKit
import Foundation
import Darwin

struct SavedState: Codable, Sendable {
    var scans: [Snapshot] = []
    var excluded: Set<String> = []
    var darkAppearance: Bool? = nil
    var storageOverview: SystemStorageReport? = nil
}

struct OperationRecord: Codable, Identifiable, Sendable {
    var id = UUID()
    var date = Date()
    let path: String
    let bytes: Int64
    let outcome: Outcome
    var destination: String? = nil
    var detail: String? = nil

    enum Outcome: String, Codable, Sendable {
        case pending = "In progress"
        case trashed = "Moved to Trash"
        case rejected = "Review again"
        case failed = "Failed"
    }

    var trashed: Bool { outcome == .trashed }
}

struct StateStore: Sendable {
    let directory: URL
    init(_ directory: URL) { self.directory = directory }

    func load() throws -> SavedState {
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent("scans.json"))
            return try JSONDecoder().decode(SavedState.self, from: data)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return .init()
        }
    }

    func save(_ state: SavedState) throws {
        _ = try load()
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(state).write(to: directory.appendingPathComponent("scans.json"), options: .atomic)
    }

    func record(_ value: OperationRecord) throws {
        let journal = directory.appendingPathComponent("Operations")
        do {
            try files.createDirectory(at: journal, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(value).write(
                to: journal.appendingPathComponent(value.id.uuidString + ".json"), options: .atomic
            )
        } catch {
            throw DiskError.journal(error.localizedDescription)
        }
    }

    func records() throws -> [OperationRecord] {
        do {
            return try files.contentsOfDirectory(at: directory.appendingPathComponent("Operations"),
                                                 includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .map { try JSONDecoder().decode(OperationRecord.self, from: Data(contentsOf: $0)) }
                .sorted { $0.date > $1.date }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return []
        }
    }
}

struct ReviewItem: Identifiable, Sendable {
    var id: String { candidate.id }
    let candidate: Candidate
    let fingerprint: Scanner.Fingerprint
}

struct FileOperations: Sendable {
    let local: LocalPaths
    let store: StateStore

    func review(_ candidates: [Candidate]) throws -> [ReviewItem] {
        for (index, candidate) in candidates.enumerated() {
            guard !candidates.dropFirst(index + 1).contains(where: {
                isInside($0.path, candidate.path) || isInside(candidate.path, $0.path)
            }) else { throw DiskError.overlap }
        }
        return try candidates.map {
            let info = try validate($0)
            let fingerprint = try Scanner.fingerprint($0.path, info: info)
            _ = try validate($0)
            try verifyAgeIfNeeded($0, fingerprint: fingerprint)
            return ReviewItem(candidate: $0, fingerprint: fingerprint)
        }
    }

    func trash(_ review: [ReviewItem]) throws -> [OperationRecord] {
        var records: [OperationRecord] = []
        var issue: String?
        let ordered = review.filter { $0.candidate.kind != .app } + review.filter { $0.candidate.kind == .app }
        for item in ordered {
            let candidate = item.candidate
            let pending = OperationRecord(path: candidate.path, bytes: item.fingerprint.bytes, outcome: .pending)
            do {
                try store.record(pending)
            } catch {
                records.append(.init(path: candidate.path, bytes: item.fingerprint.bytes, outcome: .failed,
                                     detail: error.localizedDescription))
                continue
            }

            var outcome: OperationRecord.Outcome = .rejected
            var destination: NSURL?
            var detail: String?
            do {
                let initial = try validate(candidate)
                let current = try Scanner.fingerprint(candidate.path, info: initial)
                guard current == item.fingerprint else { throw DiskError.changed(candidate.path) }
                try verifyAgeIfNeeded(candidate, fingerprint: current)
                let final = try validate(candidate)
                guard final.hasSameTimes(as: initial) else { throw DiskError.changed(candidate.path) }
                outcome = .failed
                try files.trashItem(at: candidate.url, resultingItemURL: &destination)
                outcome = .trashed
            } catch {
                detail = error.localizedDescription
            }

            let record = OperationRecord(id: pending.id, date: pending.date, path: candidate.path,
                                         bytes: item.fingerprint.bytes, outcome: outcome,
                                         destination: destination?.path, detail: detail)
            do {
                try store.record(record)
            } catch {
                issue = error.localizedDescription
            }
            records.append(record)
        }
        if let issue { throw DiskError.journal(issue) }
        return records
    }

    private func validate(_ candidate: Candidate) throws -> stat {
        let info = try Eligibility.realEntry(candidate.path)
        let anchor = try Eligibility.realEntry(candidate.anchor)
        guard info.st_uid == getuid() || candidate.kind == .app,
              Identity(info) == candidate.identity, Identity(anchor) == candidate.anchorIdentity,
              info.st_dev == anchor.st_dev else { throw DiskError.changed(candidate.path) }

        switch candidate.kind {
        case .node, .venv:
            _ = try Eligibility.folder(candidate.anchor, local: local)
            let relative = String(candidate.path.dropFirst(candidate.anchor.count))
            guard info.isDirectory, candidate.path != candidate.anchor,
                  isInside(candidate.path, candidate.anchor),
                  Eligibility.projectKind(candidate.path, device: info.st_dev) == candidate.kind,
                  relative.split(separator: "/").allSatisfy({
                      !String($0).lowercased().hasSuffix(".app") && Eligibility.mayDescend(String($0))
                  }) else { throw DiskError.ineligible(candidate.path) }
        case .uv, .derived, .xcodeCache, .staleModules:
            guard info.isDirectory, Eligibility.isKnown(candidate.path, kind: candidate.kind, local: local),
                  candidate.path == candidate.anchor else { throw DiskError.ineligible(candidate.path) }
            if candidate.kind != .uv, Applications.isXcodeRunning() {
                throw DiskError.running("Xcode and any xcodebuild commands")
            }
        case .app, .appCache, .appData, .preferences:
            guard let bundleID = candidate.bundleID, let appPath = candidate.appPath,
                  let appIdentity = candidate.appIdentity, !Applications.isRunning(bundleID) else {
                throw DiskError.running("the application")
            }
            guard let app = try? Applications.bundle(at: appPath), app.bundleID == bundleID,
                  app.identity == appIdentity, Applications.removable(appPath, local: local) else {
                throw DiskError.ineligible(appPath)
            }
            if candidate.kind == .app {
                guard info.isDirectory, candidate.path == appPath,
                      candidate.anchor == (appPath as NSString).deletingLastPathComponent else {
                    throw DiskError.ineligible(candidate.path)
                }
            } else {
                let expected = Applications.associatedPaths(bundleID, local: local)[candidate.kind]
                guard expected?.path == candidate.path, candidate.anchor == local.home.path,
                      candidate.kind == .preferences ? info.isRegular : info.isDirectory,
                      Applications.matchesBundleIdentifier(bundleID, excluding: appPath, local: local) == false else {
                    throw DiskError.ineligible(candidate.path)
                }
            }
        }
        return info
    }

    private func verifyAgeIfNeeded(_ candidate: Candidate, fingerprint: Scanner.Fingerprint) throws {
        guard candidate.kind == .staleModules else { return }
        guard Diagnostics.isStale(fingerprint) else { throw DiskError.changed(candidate.path) }
    }
}

struct InstalledApp: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let bundleID: String
    let identity: Identity
}

enum Applications {
    static func directories(local: LocalPaths) -> [URL] {
        [URL(fileURLWithPath: "/Applications"), local.home.appendingPathComponent("Applications"),
         URL(fileURLWithPath: "/System/Applications")]
    }

    static func list(local: LocalPaths) -> [InstalledApp] {
        let urls = directories(local: local) + [URL(fileURLWithPath: "/System/Applications/Utilities"),
                                              URL(fileURLWithPath: "/Applications/Utilities")]
        return urls.flatMap { directory -> [InstalledApp] in
            guard let children = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles]) else { return [] }
            return children.compactMap { try? bundle(at: $0.path) }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func bundle(at path: String) throws -> InstalledApp {
        let info = try Eligibility.realEntry(path)
        let url = URL(fileURLWithPath: path)
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard url.pathExtension.lowercased() == "app", info.isDirectory,
              let plistInfo = try? Eligibility.realEntry(plist.path), plistInfo.isRegular,
              plistInfo.st_size <= 1_048_576,
              let data = try? Data(contentsOf: plist),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = values["CFBundleIdentifier"] as? String, validIdentifier(id),
              values["CFBundlePackageType"] as? String == "APPL",
              let executable = values["CFBundleExecutable"] as? String, !executable.contains("/"),
              !["", ".", ".."].contains(executable),
              let program = try? Eligibility.realEntry(url.appendingPathComponent("Contents/MacOS/\(executable)").path),
              program.isRegular, program.st_mode & 0o111 != 0 else { throw DiskError.ineligible(path) }
        let name = values["CFBundleDisplayName"] as? String ?? values["CFBundleName"] as? String
            ?? url.deletingPathExtension().lastPathComponent
        return InstalledApp(path: path, name: name, bundleID: id, identity: Identity(info))
    }

    static func validIdentifier(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && id.utf8.count <= 160 && parts.allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
            }
        }
    }

    static func removable(_ path: String, local: LocalPaths) -> Bool {
        let temp = canonicalURL(files.temporaryDirectory).path
        let allowed = ["/Applications", local.home.appendingPathComponent("Applications").path, temp]
        return allowed.contains { path != $0 && isInside(path, $0) }
            && path.split(separator: "/").dropLast().allSatisfy {
                Eligibility.mayDescend(String($0)) && !$0.lowercased().hasSuffix(".app")
            }
            && path != canonicalURL(Bundle.main.bundleURL).path
            && !isInside(path, local.state.path)
    }

    static func associatedPaths(_ id: String, local: LocalPaths) -> [CandidateKind: URL] {
        guard validIdentifier(id), !id.lowercased().hasPrefix("com.apple."),
              id.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "com.walter.lastre") != .orderedSame else { return [:] }
        return [
            .appCache: local.userCaches.appendingPathComponent(id),
            .appData: local.home.appendingPathComponent("Library/Application Support/\(id)"),
            .preferences: local.home.appendingPathComponent("Library/Preferences/\(id).plist")
        ]
    }

    static func matchesBundleIdentifier(_ id: String, excluding path: String, local: LocalPaths) -> Bool {
        anotherRegisteredBundle(id, excluding: path)
            || list(local: local).contains {
                $0.bundleID.caseInsensitiveCompare(id) == .orderedSame && $0.path != path
            }
    }

    static func cacheOwners(local: LocalPaths) -> [String: InstalledApp] {
        let bundles = Dictionary(grouping: list(local: local)) { $0.bundleID.lowercased() }
        return Dictionary(uniqueKeysWithValues: bundles.values.compactMap { matches in
            guard matches.count == 1, let app = matches.first, removable(app.path, local: local),
                  let cache = associatedPaths(app.bundleID, local: local)[.appCache],
                  (try? Eligibility.realEntry(cache.path))?.isDirectory == true,
                  !anotherRegisteredBundle(app.bundleID, excluding: app.path) else { return nil }
            return (cache.path, app)
        })
    }

    private static func anotherRegisteredBundle(_ id: String, excluding path: String) -> Bool {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains {
            canonicalURL($0).path != path && files.fileExists(atPath: $0.path)
        }
    }

    static func inspect(_ app: InstalledApp, local: LocalPaths) throws -> [Candidate] {
        let refreshed = try bundle(at: app.path)
        guard refreshed.identity == app.identity, refreshed.bundleID == app.bundleID else {
            throw DiskError.changed(app.path)
        }
        let parent = (app.path as NSString).deletingLastPathComponent
        var entries = [(app.path, app.name, CandidateKind.app, parent)]
        if removable(app.path, local: local),
           !matchesBundleIdentifier(app.bundleID, excluding: app.path, local: local) {
            let paths = associatedPaths(app.bundleID, local: local)
            for kind in [CandidateKind.appCache, .appData, .preferences] {
                if let url = paths[kind], (try? Eligibility.realEntry(url.path)) != nil {
                    entries.append((url.path, kind.title, kind, local.home.path))
                }
            }
        }
        return try entries.map { path, name, kind, anchor in
            let info = try Eligibility.realEntry(path)
            let root = try Eligibility.realEntry(anchor)
            let size = try Scanner.fingerprint(path, info: info).bytes
            return Candidate(path: path, name: name, kind: kind, bytes: size, identity: Identity(info),
                             anchor: anchor, anchorIdentity: Identity(root),
                             bundleID: app.bundleID, appPath: app.path, appIdentity: app.identity)
        }
    }

    static func isXcodeRunning() -> Bool {
        if isRunning("com.apple.dt.Xcode") { return true }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "xcodebuild"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus != 1
        } catch {
            return true
        }
    }

    static func isRunning(_ id: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }
}
