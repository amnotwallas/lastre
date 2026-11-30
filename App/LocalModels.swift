import Foundation
import Darwin

struct LocalModel: Identifiable, Sendable {
    enum Source: String, Sendable {
        case ollama = "Ollama", lmStudio = "LM Studio", huggingFace = "Hugging Face", folder = "Folder"
    }

    var id: String { path }
    let name: String
    let path: String
    let source: Source
    let bytes: Int64
}

struct ModelFile: Sendable {
    let path: String
    let identity: Identity
    let bytes: Int64
    let hasHardLinks: Bool

    init(path: String, info: stat) {
        self.path = path
        identity = Identity(info)
        bytes = info.allocated
        hasHardLinks = info.st_nlink > 1
    }
}

struct ModelInventory: Sendable {
    var id = UUID()
    let models: [LocalModel]
    let files: [ModelFile]
    let issues: [ScanIssue]
    let folder: URL?

    func additionalBytes(on device: Int32, outside roots: [String]) -> Int64 {
        files.reduce(0) { total, file in
            guard file.identity.device == device, roots.isEmpty || !file.hasHardLinks,
                  !roots.contains(where: { isInside(file.path, $0) }) else { return total }
            return total + file.bytes
        }
    }
}

enum LocalModels {
    private static let weightExtensions = ["gguf", "safetensors", "onnx"]

    static func isWeightFile(_ path: String) -> Bool {
        weightExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func defaultLocations(home: URL) -> [(URL, LocalModel.Source)] {
        [
            (home.appendingPathComponent(".ollama/models"), .ollama),
            (home.appendingPathComponent(".lmstudio/models"), .lmStudio),
            (home.appendingPathComponent(".cache/huggingface/hub"), .huggingFace)
        ]
    }

    static func discover(home: URL, folder: URL? = nil) throws -> ModelInventory {
        var models: [LocalModel] = []
        var issues: [ScanIssue] = []
        var modelFiles: [Identity: ModelFile] = [:]
        func include(_ file: ModelFile) { modelFiles[file.identity] = file }

        func record(_ path: String, _ reason: String) {
            if issues.count < 30 { issues.append(.init(path: path, reason: reason)) }
        }

        for (url, source) in folder.map({ [($0, .folder)] }) ?? defaultLocations(home: home) {
            try Task.checkCancellation()
            do {
                let info = try Eligibility.realEntry(url.path)
                guard info.isDirectory else { continue }
                switch source {
                case .ollama:
                    models += try ollama(in: url, include: include, onIssue: record)
                case .huggingFace:
                    models += try huggingFace(in: url, include: include, onIssue: record)
                case .lmStudio, .folder:
                    try Scanner.walk(url.path, info: info, onIssue: record) { path, entry in
                        guard entry.isRegular, entry.st_size > 0, isWeightFile(path) else { return }
                        let name = (path as NSString).lastPathComponent
                        include(ModelFile(path: path, info: entry))
                        models.append(LocalModel(name: name, path: path, source: source, bytes: entry.allocated))
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch DiskError.access(_, let code) where code == ENOENT && folder == nil {
                continue
            } catch {
                record(url.path, error.localizedDescription)
            }
        }
        return .init(models: models.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }, files: Array(modelFiles.values), issues: issues, folder: folder)
    }

    private struct Manifest: Decodable {
        struct Layer: Decodable {
            let mediaType: String?
            let digest: String
            let size: Int64?
        }

        let config: Layer?
        let layers: [Layer]?
        let manifests: [Manifest]?
        let digest: String?
    }

    private static func ollama(in root: URL, include: (ModelFile) -> Void, onIssue: @escaping (String, String) -> Void) throws -> [LocalModel] {
        let manifests = root.appendingPathComponent("manifests").path
        let info = try Eligibility.realEntry(manifests)
        guard info.isDirectory else { return [] }
        var models: [LocalModel] = []
        try Scanner.walk(manifests, info: info, onIssue: onIssue) { path, entry in
            let parts = path.dropFirst(manifests.count).split(separator: "/")
            guard entry.isRegular, parts.count == 4,
                  let manifest = readManifest(path),
                  let blobs = ollamaBlobs(manifest, root: root, depth: 0) else { return }
            var seen = Set<Identity>()
            let bytes = blobs.reduce(Int64(0)) { total, blob in
                guard seen.insert(blob.identity).inserted else { return total }
                include(blob)
                return total + blob.bytes
            }
            let leaf = "\(parts[2]):\(parts[3])"
            let name = switch (parts[0], parts[1]) {
            case ("registry.ollama.ai", "library"): leaf
            case ("registry.ollama.ai", _): "\(parts[1])/\(leaf)"
            default: "\(parts[0])/\(parts[1])/\(leaf)"
            }
            models.append(LocalModel(name: name, path: path, source: .ollama, bytes: bytes))
        }
        return models
    }

    private static func readManifest(_ path: String) -> Manifest? {
        let limit = 256 * 1024
        guard let expected = try? Eligibility.realEntry(path), expected.isRegular else { return nil }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.isRegular, Identity(info) == Identity(expected),
              info.st_size > 0, info.st_size <= limit else { return nil }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    private static func blobPath(_ digest: String, root: URL) -> String? {
        let hex = digest.dropFirst("sha256:".count)
        guard digest.hasPrefix("sha256:"), hex.utf8.count == 64, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return root.appendingPathComponent("blobs/sha256-" + hex).path
    }

    private static func ollamaBlobs(_ manifest: Manifest, root: URL, depth: Int) -> [ModelFile]? {
        // shortcut: six nested manifests, use a visited set if Ollama adds deeper lists.
        guard depth < 6 else { return nil }
        if let variants = manifest.manifests {
            let available = variants.compactMap { ollamaBlobs($0, root: root, depth: depth + 1) }.flatMap { $0 }
            return available.isEmpty ? nil : available
        }
        if let digest = manifest.digest, let path = blobPath(digest, root: root), let child = readManifest(path) {
            return ollamaBlobs(child, root: root, depth: depth + 1)
        }
        guard let layers = manifest.layers, layers.contains(where: {
            $0.mediaType == "application/vnd.ollama.image.model" || $0.mediaType == "application/vnd.ollama.image.tensor"
        }) else { return nil }
        let entries = layers + (manifest.config.map { [$0] } ?? [])
        let blobs = entries.compactMap { layer -> ModelFile? in
            guard let path = blobPath(layer.digest, root: root),
                  let info = try? Eligibility.realEntry(path), info.isRegular, info.st_size > 0,
                  layer.size == nil || layer.size == info.st_size else { return nil }
            return ModelFile(path: path, info: info)
        }
        return blobs.count == entries.count ? blobs : nil
    }

    private static func huggingFace(in root: URL, include: (ModelFile) -> Void, onIssue: @escaping (String, String) -> Void) throws -> [LocalModel] {
        let repos = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return try repos.compactMap { repo in
            try Task.checkCancellation()
            let name = repo.lastPathComponent
            guard name.hasPrefix("models--"), name.count > 8 else { return nil }
            let snapshots = repo.appendingPathComponent("snapshots").path
            let info: stat
            do {
                info = try Eligibility.realEntry(snapshots)
            } catch DiskError.access(_, let code) where code == ENOENT {
                return nil
            } catch {
                onIssue(snapshots, error.localizedDescription)
                return nil
            }
            guard info.isDirectory else { return nil }
            var seen = Set<Identity>()
            var bytes: Int64 = 0
            try Scanner.walk(snapshots, info: info, inspectAll: true, onIssue: onIssue) { path, entry in
                let file = (path as NSString).lastPathComponent.lowercased()
                guard weightExtensions.contains((file as NSString).pathExtension)
                    || (file.hasPrefix("pytorch_model") && file.hasSuffix(".bin"))
                    || ["tf_model.h5", "flax_model.msgpack"].contains(file) else { return }
                let received: ModelFile
                if entry.isRegular {
                    guard entry.st_size > 0 else { return }
                    received = ModelFile(path: path, info: entry)
                } else {
                    guard entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) else { return }
                    let target = canonicalURL(URL(fileURLWithPath: path)).path
                    guard isInside(target, repo.appendingPathComponent("blobs").path)
                        || isInside(target, root.appendingPathComponent("blobs").path),
                          !target.hasSuffix(".incomplete"),
                          let resolved = try? Eligibility.realEntry(target), resolved.isRegular,
                          resolved.st_size > 0 else { return }
                    received = ModelFile(path: target, info: resolved)
                }
                if seen.insert(received.identity).inserted {
                    include(received)
                    bytes += received.bytes
                }
            }
            guard !seen.isEmpty else { return nil }
            return LocalModel(name: String(name.dropFirst(8)).replacingOccurrences(of: "--", with: "/"),
                              path: repo.path, source: .huggingFace, bytes: bytes)
        }
    }
}
