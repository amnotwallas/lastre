import Foundation

@main
struct Verification {
    static func main() async throws {
        let fm = FileManager.default
        let root = canonicalURL(fm.temporaryDirectory)
            .appendingPathComponent("Lastre-test-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let workspace = root.appendingPathComponent("Projects")
        let node = workspace.appendingPathComponent("portfolio/node_modules")
        let venv = workspace.appendingPathComponent("sentinel/.venv")
        let nested = node.appendingPathComponent("dep/node_modules")
        let unrelatedNode = workspace.appendingPathComponent("Archive/node_modules")
        let unrelatedVenv = workspace.appendingPathComponent("Backup/.venv")
        for dir in [venv, nested, unrelatedNode, unrelatedVenv] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let nodeManifest = node.deletingLastPathComponent().appendingPathComponent("package.json")
        try Data("{}".utf8).write(to: nodeManifest)
        try Data("home = /usr/bin\n".utf8).write(to: venv.appendingPathComponent("pyvenv.cfg"))
        try Data("invalid manifest".utf8).write(to: unrelatedNode.deletingLastPathComponent().appendingPathComponent("package.json"))
        try Data("invalid environment".utf8).write(to: unrelatedVenv.appendingPathComponent("pyvenv.cfg"))
        try Data(repeating: 42, count: 32_768).write(to: node.appendingPathComponent("data"))
        try fm.createSymbolicLink(at: workspace.appendingPathComponent("escape"), withDestinationURL: root)
        let local = LocalPaths(home: root, state: root.appendingPathComponent("State"))
        let scope = Scope(folder: workspace.path, includeKnownCaches: true)
        let first = try Scanner.scan(scope, local: local) { _ in }
        precondition(first.issues.isEmpty && Set(first.candidates.map(\.path)) == [node.path, venv.path] && first.files == 5)
        try Data(repeating: 42, count: 131_072).write(to: node.appendingPathComponent("more"))
        let second = try Scanner.scan(scope, local: local) { _ in }
        let candidate = second.candidates.first { $0.path == node.path }!
        let state = StateStore(local.state)
        let emptyLog = try state.records()
        precondition(emptyLog.isEmpty)
        try state.save(.init(scans: [first, second], excluded: []))
        let restored = try state.load()
        precondition(restored.scans.map(\.id) == [first.id, second.id])
        let corruptStore = StateStore(root.appendingPathComponent("Corrupt"))
        try fm.createDirectory(at: corruptStore.directory, withIntermediateDirectories: true)
        let corruptURL = corruptStore.directory.appendingPathComponent("scans.json")
        let corrupt = Data("Unreadable original scan".utf8)
        try corrupt.write(to: corruptURL)
        do {
            try corruptStore.save(.init())
            preconditionFailure("Unreadable history was overwritten")
        } catch is DecodingError {}
        let preserved = try Data(contentsOf: corruptURL)
        precondition(preserved == corrupt)
        let history = History.entries(for: candidate, in: restored.scans, current: second)
        precondition(history.count == 2 && history.last?.delta == 131_072)
        var paletteTotals = StorageTotals()
        paletteTotals.add(6, to: .apps)
        paletteTotals.add(11, to: .projects)
        paletteTotals.add(23, to: .caches)
        paletteTotals.add(1, to: .other)
        let legacy = try JSONDecoder().decode(StorageTotals.self, from: Data(#"{"bytes":[6,11,23,1,0,0]}"#.utf8))
        precondition(legacy.classifiedSegments == [6, 11, 23, 1, 0, 0, 0, 0])
        paletteTotals.add(13, to: .aiModels)
        paletteTotals.add(27, to: .downloads)
        precondition(paletteTotals.classifiedSegments == [6, 11, 23, 1, 0, 0, 13, 27])
        precondition(paletteTotals.segments(used: 5_000, free: 8_000) == [6, 11, 23, 1, 4919, 8000, 13, 27])
        let classifiedRoot = root.appendingPathComponent("Classification")
        let project = classifiedRoot.appendingPathComponent("web")
        let manifest = project.appendingPathComponent("package.json")
        let source = project.appendingPathComponent("src/index.js")
        let payload = project.appendingPathComponent("Export.app/Contents/resource")
        for file in [manifest, source, payload, classifiedRoot.appendingPathComponent("loose.txt")] {
            try writeFixture(file)
        }
        try Data(repeating: 42, count: 32_768).write(to: source)
        let duplicate = source.deletingLastPathComponent().appendingPathComponent("hard-link")
        try fm.linkItem(at: source, to: duplicate)
        let classificationScope = Scope(folder: project.path, includeKnownCaches: false)
        var latestProgress = ScanProgress()
        let classification = try Scanner.scan(classificationScope, local: local) { latestProgress = $0 }
        let classified = classification.totals.classifiedSegments
        let sourceEstimate = try statEntry(source.path).allocated
        let manifestEstimate = try statEntry(manifest.path).allocated
        precondition(classified[StorageGroup.projects.rawValue] >= sourceEstimate + manifestEstimate,
                     "source files belong to the project identified by its manifest")
        precondition(classified[StorageGroup.projects.rawValue] < sourceEstimate * 2 + manifestEstimate,
                     "hard-linked source files count once")
        precondition(classified[StorageGroup.other.rawValue] == 0,
                     "source files do not appear in Other inside a recognized project")
        precondition(classified[StorageGroup.apps.rawValue] > 0, "nested app bundles remain separate")
        precondition(latestProgress.files == 4 && latestProgress.bytes == classified.reduce(0, +))
        let map = StorageMapLayout(values: [20_000, 32, 190, 1, 179_777, 300_000, 0, 88])
        let markers = map.markers(width: 900)
        let projectMark = markers.first { $0.category == .projects }!
        let cacheMark = markers.first { $0.category == .caches }!
        let downloadMark = markers.first { $0.category == .downloads }!
        precondition(projectMark.y != cacheMark.y, "adjacent tiny categories have distinct markers")
        precondition(map.category(x: projectMark.x, y: projectMark.y, width: 900) == .projects)
        precondition(map.category(x: downloadMark.x, y: downloadMark.y, width: 900) == .downloads)
        precondition(map.category(x: 18, y: 60, width: 900) == .apps)
        precondition(map.category(x: 550, y: 60, width: 900) == .free)
        precondition(map.slices.first { $0.category == .projects }!.share * 900 < 1)
        let bounded = second.totals.segments(used: 8, free: 5)
        precondition(bounded.reduce(0, +) == 13 && bounded.allSatisfy { $0 >= 0 })
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Scanner.scan(scope, local: local) { _ in }
        }
        do {
            _ = try await cancelled.value
            preconditionFailure("cancelación ignorada")
        } catch is CancellationError {}
        let afterCancellation = try state.load()
        precondition(afterCancellation.scans.last!.id == second.id)
        let operation = FileOperations(local: local, store: state)
        let review = try operation.review([candidate])
        try fm.moveItem(at: node, to: node.deletingLastPathComponent().appendingPathComponent("original"))
        try fm.createSymbolicLink(at: node, withDestinationURL: venv)
        let rejected = try operation.trash(review)
        precondition(rejected.first?.trashed == false && fm.fileExists(atPath: venv.path))
        try fm.removeItem(at: node)
        try fm.moveItem(at: node.deletingLastPathComponent().appendingPathComponent("original"), to: node)
        let updated = try Scanner.scan(scope, local: local) { _ in }
        let valid = updated.candidates.first { $0.path == node.path }!
        let validDevReview = try operation.review([valid])
        try fm.removeItem(at: nodeManifest)
        let invalidDev = try operation.trash(validDevReview)
        precondition(invalidDev.first?.outcome == .rejected && fm.fileExists(atPath: node.path))
        try Data("{}".utf8).write(to: nodeManifest)
        let changed = try operation.review([valid])
        try Data(repeating: 6, count: 4096).write(to: node.appendingPathComponent("after-review"))
        let changedResult = try operation.trash(changed)
        precondition(changedResult.first?.outcome == .rejected && fm.fileExists(atPath: node.path))
        let result = try operation.trash(operation.review([valid]))
        precondition(result.first?.trashed == true && !fm.fileExists(atPath: node.path))
        let moved = result.first!.destination!
        precondition(fm.fileExists(atPath: moved))
        try fm.moveItem(atPath: moved, toPath: node.path)
        let records = try state.records()
        precondition(records.filter { $0.trashed }.count == 1)
        print("Dev: two scans, +131072 B delta, persisted history, cancellation, symlink rejection, real Trash")

        let denied = workspace.appendingPathComponent("denied")
        try fm.createDirectory(at: denied, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied.path)
        let partial = try Scanner.scan(scope, local: local) { _ in }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
        precondition(partial.issueCount > 0 && partial.issues.contains { $0.path == denied.path })

        let uv = local.uvCaches[0]
        try fm.createDirectory(at: uv, withIntermediateDirectories: true)
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8).write(to: uv.appendingPathComponent("CACHEDIR.TAG"))
        try writeFixture(local.xcodeCache.appendingPathComponent("sample"))
        let cacheScan = try Scanner.scan(scope, local: local) { _ in }
        precondition(cacheScan.candidates.contains { $0.kind == .uv && !$0.kind.isDev } && !CandidateKind.derived.isDev)
        let cache = cacheScan.candidates.first { $0.kind == .xcodeCache }!
        try restore(try operation.trash(operation.review([cache])))

        let id = "org.lastre.fixture.\(UUID().uuidString)"
        let appURL = root.appendingPathComponent("Applications/Example.app")
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        let executable = appURL.appendingPathComponent("Contents/MacOS/example")
        try writeFixture(executable)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let values = ["CFBundleIdentifier": id, "CFBundleExecutable": "example", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: plist)
        let associated = Applications.associatedPaths(id, local: local)
        try writeFixture(associated[.appCache]!.appendingPathComponent("cache"))
        let unknownCache = root.appendingPathComponent("Library/Caches/Unknown/cache")
        try writeFixture(unknownCache)
        try writeFixture(associated[.appData]!.appendingPathComponent("personal"))
        try writeFixture(associated[.preferences]!)
        let listed = Applications.list(local: local).first { $0.path == appURL.path }!
        let appCaches = try Scanner.scan(scope, local: local) { _ in }.candidates.filter { $0.kind == .appCache }
        precondition(appCaches.map(\.path) == [associated[.appCache]!.path] && appCaches[0].name == listed.name)
        let cacheOverview = try SystemStorage.analyze(root: root, local: local) { _ in }
        precondition(cacheOverview.userCacheFolders?.contains {
            $0.path == associated[.appCache]!.path && $0.name == listed.name && $0.bytes == appCaches[0].bytes
        } == true)
        precondition(cacheOverview.userCacheFolders?.contains {
            $0.path == unknownCache.deletingLastPathComponent().path && $0.name == nil
        } == true)
        try restore(try operation.trash(operation.review(appCaches)))
        precondition(fm.fileExists(atPath: appURL.path) && fm.fileExists(atPath: unknownCache.path))
        let entries = try Applications.inspect(listed, local: local)
        precondition(entries.count == 4 && entries.filter { $0.kind.isPersonal }.count == 2)
        let uninstall = try operation.trash(operation.review(entries.filter { !$0.kind.isPersonal }))
        precondition(uninstall.count == 2)
        precondition(fm.fileExists(atPath: associated[.appData]!.path))
        precondition(fm.fileExists(atPath: associated[.preferences]!.path))
        try restore(uninstall)
        print("Caches + Apps: recognized uv and Xcode; real Trash for Xcode cache and temporary app; personal files preserved")

        let module = local.staleModules.appendingPathComponent("old.pcm")
        try writeFixture(module)
        let initialSystem = try await Diagnostics.read(path: workspace.path, local: local)
        precondition(initialSystem.volume?.capacity ?? 0 > 0 && initialSystem.cpu != nil)
        precondition(initialSystem.recommendation == nil)
        for url in [module, local.staleModules] {
            try fm.setAttributes([.modificationDate: Date.now.addingTimeInterval(-40 * 86_400)],
                                 ofItemAtPath: url.path)
        }
        let stale = try await Diagnostics.read(path: workspace.path, local: local)
        let maintenance = try operation.trash(operation.review([stale.recommendation!]))
        let after = try await Diagnostics.read(path: workspace.path, local: local)
        precondition(after.recommendation == nil)
        try restore(maintenance)
        print("System: on-demand metrics, fresh cache omitted, 40-day-old module cache reviewed and moved to Trash")
        try verifyLocalModels(home: root)
        try verifySystemStorage(in: root.appendingPathComponent("Overview"))
    }

    private static func verifySystemStorage(in root: URL) throws {
        let fm = FileManager.default
        let app = root.appendingPathComponent("Applications/Sample.app/Contents/data")
        let cache = root.appendingPathComponent("Library/Caches/tool/cache")
        let project = root.appendingPathComponent("Projects/sample/project")
        let weights = root.appendingPathComponent(".lmstudio/models/test/sample/sample.gguf")
        let desktopRepository = root.appendingPathComponent("Desktop/Github/example/package.json")
        let media = root.appendingPathComponent("Movies/plain/movie.mov")
        let library = root.appendingPathComponent("Pictures/Private.photoslibrary/originals/data")
        let downloads = root.appendingPathComponent("Downloads")
        let archive = downloads.appendingPathComponent("archive.zip")
        let downloadedWeights = downloads.appendingPathComponent("new-model.gguf")
        for path in [app, cache, project, weights, desktopRepository, media, library, archive, downloadedWeights] {
            try writeFixture(path)
        }
        let alias = root.appendingPathComponent("Library/Caches/tool/shared")
        try fm.linkItem(at: app, to: alias)
        try fm.linkItem(at: weights, to: downloads.appendingPathComponent("linked-model.gguf"))

        let local = LocalPaths(home: root, state: root.appendingPathComponent("State"))
        let report = try SystemStorage.analyze(root: root, local: local) { _ in }
        let measured = report.totals.classifiedSegments
        let appBytes = try statEntry(app.path).allocated
        let cacheBytes = try statEntry(cache.path).allocated
        let weightsBytes = try statEntry(weights.path).allocated
        precondition(measured[StorageGroup.apps.rawValue] == appBytes, "shared app roots and files count once")
        precondition(measured[StorageGroup.caches.rawValue] == cacheBytes, "a linked app file stays in Apps")
        precondition(report.userCacheFolders?.first?.bytes == cacheBytes, "cache details count the same unique bytes as the summary")
        let projectLocations = report.locations?.filter { $0.category == .projects } ?? []
        precondition(projectLocations.count == 2, "desktop repository locations are included once")
        precondition(projectLocations.contains { $0.path.lowercased().hasSuffix("/desktop/github") && $0.bytes > 0 })
        precondition(projectLocations.reduce(0) { $0 + $1.bytes } == measured[StorageGroup.projects.rawValue])
        precondition(measured[StorageGroup.aiModels.rawValue] == weightsBytes)
        let downloadBytes = try statEntry(archive.path).allocated + statEntry(downloadedWeights.path).allocated
        precondition(measured[StorageGroup.downloads.rawValue] == downloadBytes, "Downloads counts its files once")
        let downloadLocation = report.locations?.first { $0.category == .downloads }
        precondition(downloadLocation?.path == downloads.path && downloadLocation?.bytes == downloadBytes)
        let scoped = try Scanner.scan(Scope(folder: downloads.path, includeKnownCaches: false), local: local) { _ in }
        precondition(scoped.totals.classifiedSegments[StorageGroup.downloads.rawValue] == downloadBytes + weightsBytes)
        let mediaBytes = try statEntry(media.path).allocated
        precondition(measured[StorageGroup.other.rawValue] == mediaBytes, "startup analysis leaves the Pictures folder outside its scope")
        precondition(report.issues.isEmpty && report.volume.used > measured.reduce(0, +))
        precondition(report.totals.segments(used: report.volume.used, free: report.volume.free).reduce(0, +)
                     == report.volume.capacity)
        let store = StateStore(local.state)
        try store.save(.init(storageOverview: report))
        let restored = try store.load()
        precondition(restored.storageOverview?.id == report.id && restored.scans.isEmpty)
        print("Home: startup storage breakdown, unique files in Apps, Caches, AI Models and Downloads, persisted separately")
    }

    private static func verifyLocalModels(home: URL) throws {
        let fm = FileManager.default
        let ollama = home.appendingPathComponent(".ollama/models")
        let digest = String(repeating: "a", count: 64)
        let layer = ["mediaType": "application/vnd.ollama.image.model", "digest": "sha256:" + digest]
        let blob = ollama.appendingPathComponent("blobs/sha256-" + digest)
        try writeFixture(blob)
        let manifest = ollama.appendingPathComponent("manifests/registry.ollama.ai/library/atlas/latest")
        let missing = ollama.appendingPathComponent("manifests/registry.ollama.ai/library/incomplete/latest")
        let secondTag = ollama.appendingPathComponent("manifests/registry.ollama.ai/library/atlas/alias")
        let childDigest = String(repeating: "b", count: 64)
        let child = ollama.appendingPathComponent("blobs/sha256-" + childDigest)
        for file in [manifest, missing, child, secondTag] { try writeFixture(file) }
        let content = try JSONSerialization.data(withJSONObject: ["layers": [layer]])
        try content.write(to: child)
        try content.write(to: secondTag)
        try JSONSerialization.data(withJSONObject: ["manifests": [["digest": "sha256:" + childDigest]]]).write(to: manifest)
        try JSONSerialization.data(withJSONObject: ["layers": [[
            "mediaType": layer["mediaType"]!,
            "digest": "sha256:" + String(repeating: "c", count: 64)
        ]]]).write(to: missing)

        let lm = home.appendingPathComponent(".lmstudio/models/studio/mistral/mistral-q4.gguf")
        try writeFixture(lm)

        let hub = home.appendingPathComponent(".cache/huggingface/hub")
        let repo = hub.appendingPathComponent("models--studio--atlas")
        let weight = repo.appendingPathComponent("blobs/local-weights")
        try writeFixture(weight)
        for revision in ["123", "456"] {
            let snapshot = repo.appendingPathComponent("snapshots/" + revision)
            try fm.createDirectory(at: snapshot, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: snapshot.appendingPathComponent("model.safetensors"), withDestinationURL: weight)
        }
        try fm.createSymbolicLink(at: repo.appendingPathComponent("snapshots/123/outside.gguf"), withDestinationURL: lm)
        try writeFixture(hub.appendingPathComponent("models--only-metadata/snapshots/1/config.json"))

        let result = try LocalModels.discover(home: home)
        precondition(result.issues.isEmpty && result.models.count == 4)
        precondition(result.models.contains { $0.source == .ollama && $0.name == "atlas:latest" && $0.bytes > 0 })
        precondition(result.models.contains { $0.source == .lmStudio && $0.path == lm.path })
        let hfWeight = try statEntry(weight.path).allocated
        precondition(result.models.contains { $0.source == .huggingFace && $0.name == "studio/atlas" && $0.bytes == hfWeight })

        let device = try statEntry(home.path).st_dev
        let lmBytes = try statEntry(lm.path).allocated
        let blobBytes = try statEntry(blob.path).allocated
        precondition(result.files.count == 3)
        precondition(result.additionalBytes(on: device, outside: []) == hfWeight + lmBytes + blobBytes)
        precondition(result.additionalBytes(on: device, outside: [hub.path]) == lmBytes + blobBytes)
        precondition(result.additionalBytes(on: device, outside: [home.path]) == 0)

        let scope = Scope(folder: home.path, includeKnownCaches: false)
        let local = LocalPaths(home: home, state: home.appendingPathComponent("State"))
        let withModels = try Scanner.scan(scope, local: local, modelFiles: Set(result.files.map(\.identity))) { _ in }
        precondition(withModels.totals.classifiedSegments[StorageGroup.aiModels.rawValue] == hfWeight + lmBytes + blobBytes)

        let chosen = home.appendingPathComponent("Models on another disk")
        let standalone = chosen.appendingPathComponent("gemma.gguf")
        try writeFixture(standalone)
        try writeFixture(chosen.appendingPathComponent("generic.bin"))
        try fm.createSymbolicLink(at: chosen.appendingPathComponent("alias.gguf"), withDestinationURL: lm)
        let custom = try LocalModels.discover(home: home, folder: chosen)
        precondition(custom.models.map(\.path) == [standalone.path])
        print("AI models: Ollama manifests, LM Studio, Hugging Face shared revisions, incomplete models, and custom files")
    }

    private static func writeFixture(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 27, count: 8192).write(to: file)
    }

    private static func restore(_ results: [OperationRecord]) throws {
        for record in results.reversed() {
            precondition(record.trashed && !FileManager.default.fileExists(atPath: record.path), "\(record)")
            try FileManager.default.moveItem(atPath: record.destination!, toPath: record.path)
        }
    }
}
