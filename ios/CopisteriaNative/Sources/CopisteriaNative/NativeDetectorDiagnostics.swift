import Foundation

#if canImport(Darwin)
import Darwin
import os

/// Opt-in, per-scan memory checkpoints for diagnosing detector failures.
final class NativeDetectorDiagnostics {
    let logURL: URL

    private let width: Int
    private let height: Int
    private let startedAt = ProcessInfo.processInfo.systemUptime
    private let fileHandle: FileHandle
    private let lock = NSLock()

    init?(width: Int, height: Int) {
        guard ProcessInfo.processInfo.environment["COPISTERIA_SCAN_DIAGNOSTICS"] == "1",
              width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height

        do {
            let caches = try FileManager.default.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let directory = caches.appendingPathComponent("copisteria-scan-diagnostics", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            logURL = directory.appendingPathComponent("\(UUID().uuidString).jsonl")
            guard FileManager.default.createFile(atPath: logURL.path, contents: nil) else { return nil }
            fileHandle = try FileHandle(forWritingTo: logURL)
        } catch {
            return nil
        }

        record("init")
        let memory = Self.memorySnapshot()
        let footprint = Self.mebibytes(memory.currentFootprint)
        let peak = Self.mebibytes(memory.peakFootprint)
        fputs("Copisteria scan diagnostics: stage=init footprintMiB=\(footprint) peakMiB=\(peak) log=\(logURL.path)\n", stderr)
    }

    deinit { try? fileHandle.close() }

    func record(_ stage: String, metadata: [String: Int] = [:]) {
        lock.lock()
        defer { lock.unlock() }

        let memory = Self.memorySnapshot()
        var entry: [String: Any] = [
            "stage": stage,
            "width": width,
            "height": height,
            "elapsedSeconds": ProcessInfo.processInfo.systemUptime - startedAt
        ]
        if let footprint = memory.currentFootprint { entry["physFootprintBytes"] = footprint }
        if let peak = memory.peakFootprint { entry["peakPhysFootprintBytes"] = peak }
        if let available = Self.availableMemory() {
            entry["availableProcessMemoryBytes"] = available
        }
        for (key, value) in metadata { entry[key] = value }

        do {
            var line = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
            line.append(0x0A)
            try fileHandle.write(contentsOf: line)
            try fileHandle.synchronize()
        } catch {
            // Diagnostics must never interrupt a scan.
        }

        fputs("Copisteria scan diagnostics: stage=\(stage) footprintMiB=\(Self.mebibytes(memory.currentFootprint)) peakMiB=\(Self.mebibytes(memory.peakFootprint))\n", stderr)
    }

    private static func memorySnapshot() -> (currentFootprint: UInt64?, peakFootprint: UInt64?) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (nil, nil) }
        return (UInt64(info.phys_footprint), UInt64(info.ledger_phys_footprint_peak))
    }

    private static func availableMemory() -> UInt64? {
        #if os(iOS)
        let value = os_proc_available_memory()
        return value > 0 ? UInt64(value) : nil
        #else
        return nil
        #endif
    }

    private static func mebibytes(_ bytes: UInt64?) -> String {
        guard let bytes else { return "unavailable" }
        return String(format: "%.1f", Double(bytes) / 1_048_576)
    }
}
#endif
