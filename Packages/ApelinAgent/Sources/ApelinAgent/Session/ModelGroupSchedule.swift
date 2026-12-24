import ApelinCore
import ApelinProtocol
import Darwin
import Foundation

/// One stable lock protects read-modify-rename across all session workers. No credentials or prompts.
struct ModelGroupSchedule: Sendable {
    let root: URL
    private struct Entry: Codable {
        var cursor = 0
        var until: [String: Date] = [:]
        var touched = Date()
    }

    private func update<T>(_ group: AgentModelGroup, now: Date, _ change: (inout Entry) -> T) -> T? {
        let file = "model-group-route.json"
        do {
            guard let dir = try SafeFile.openDirectory(atPath: root.path) else { return nil }
            defer { close(dir) }
            return try SafeFile.withLock(in: dir, named: ".model-group-route.lock", checkMode: true) {
                var entries: [String: Entry] = [:]
                let fd = openat(dir, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                if fd >= 0 {
                    defer { close(fd) }
                    try SafeFile.checkOwnedRegular(fd, maxBytes: 2_097_152)
                    let bytes = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
                    entries = try JSONDecoder().decode([String: Entry].self, from: bytes)
                } else if errno != ENOENT { throw SafeFile.posixError() }
                entries = entries.filter { now.timeIntervalSince($0.value.touched) < 30 * 86400 }
                var entry = entries[group.id] ?? Entry()
                entry.until = entry.until.filter { $0.value > now && $0.value.timeIntervalSince(now) <= 86400 }
                entry.touched = now
                let result = change(&entry)
                entries[group.id] = entry
                try SafeFile.writeAtomic(JSONEncoder().encode(entries), named: file, in: dir, prefix: ".route-")
                return result
            }
        } catch { return nil } // Unavailable shared state must never block chat.
    }

    private func key(_ member: WorkflowModel) -> String { member.provider.rawValue + ":" + member.model }

    func order(_ group: AgentModelGroup, now: Date = Date()) -> [WorkflowModel] {
        var seen = Set<WorkflowModel>()
        let members = group.members.filter { seen.insert($0).inserted }
        guard !members.isEmpty else { return [] }
        return update(group, now: now) { entry in
            let start = group.strategy == .roundRobin ? max(0, entry.cursor) % members.count : 0
            let rotated = Array(members[start...]) + Array(members[..<start])
            let ready = rotated.filter { entry.until[key($0)] == nil }
            // Probe once if all are cooling, preferring the earliest recovery.
            let order = ready.isEmpty ? Array(rotated.sorted { (entry.until[key($0)] ?? now) < (entry.until[key($1)] ?? now) }.prefix(1)) : ready
            if group.strategy == .roundRobin, let first = order.first, let index = members.firstIndex(of: first) {
                entry.cursor = (index + 1) % members.count
            }
            return order
        } ?? members
    }

    func cool(_ member: WorkflowModel, in group: AgentModelGroup, seconds: TimeInterval, now: Date = Date()) {
        _ = update(group, now: now) { entry in
            let id = key(member)
            entry.until[id] = max(entry.until[id] ?? now, now.addingTimeInterval(seconds))
        }
    }
}
