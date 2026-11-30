import Foundation
import Darwin

struct SystemReading: Sendable {
    let date: Date
    let volume: Volume?
    let pressure: String
    let cpu: Double?
    let recommendation: Candidate?
    let note: String?
}

enum Diagnostics {
    static func read(path: String, local: LocalPaths) async throws -> SystemReading {
        let volume = try? Volume.read(at: path)
        var level: Int32 = 0
        var length = MemoryLayout<Int32>.size
        let measured = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nil, 0) == 0
        let pressure: String
        switch measured ? level : 0 {
        case 1: pressure = "Normal"
        case 2: pressure = "Elevated"
        case 4: pressure = "Critical"
        default: pressure = "Unavailable"
        }
        let start = cpuTicks()
        try await Task.sleep(for: .seconds(1))
        let end = cpuTicks()
        let cpu: Double?
        if let start, let end, end.total > start.total, end.active >= start.active {
            cpu = Double(end.active - start.active) / Double(end.total - start.total)
        } else {
            cpu = nil
        }
        var recommended: Candidate?
        var note: String?
        let moduleCache = local.staleModules.path
        if !Applications.isXcodeRunning() {
            do {
                let info = try Eligibility.realEntry(moduleCache)
                if info.isDirectory, info.st_uid == getuid() {
                    let fingerprint = try Scanner.fingerprint(moduleCache, info: info)
                    if isStale(fingerprint), fingerprint.bytes > 0 {
                        recommended = .init(path: moduleCache, name: CandidateKind.staleModules.title,
                                            kind: .staleModules, bytes: fingerprint.bytes, identity: Identity(info),
                                            anchor: moduleCache, anchorIdentity: Identity(info))
                    }
                }
            } catch DiskError.access(_, let code) where code == ENOENT {
                // Without an existing cache there is no maintenance action.
            } catch {
                note = error.localizedDescription
            }
        }
        return .init(date: .now, volume: volume, pressure: pressure, cpu: cpu,
                     recommendation: recommended, note: note)
    }

    static func isStale(_ fingerprint: Scanner.Fingerprint) -> Bool {
        fingerprint.newest < Date.now.addingTimeInterval(-30 * 86_400)
    }

    private static func cpuTicks() -> (active: UInt64, total: UInt64)? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = load.cpu_ticks
        let active = UInt64(user) + UInt64(system) + UInt64(nice)
        return (active, active + UInt64(idle))
    }
}
