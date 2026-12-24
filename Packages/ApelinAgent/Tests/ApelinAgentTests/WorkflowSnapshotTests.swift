@testable import ApelinAgentWorker
import Foundation
import Testing

struct WorkflowSnapshotTests {
    @Test func frozenReview() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func write(_ path: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        try write("source.swift", "same\nold\n")
        try write("gone.m", "removed")
        let base = try WorkflowSnapshot.capture(root: root)
        try fm.removeItem(at: root.appendingPathComponent("gone.m"))
        try write("source.swift", "same\nreplacement\n")
        try write("empty.h", "")
        try write("Secrets.swift", "hidden")
        try write("binary.c", "hidden\0")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("link.swift").path, withDestinationPath: "Secrets.swift")
        let snapshot = try WorkflowSnapshot.capture(root: root)
        let frozen = try JSONDecoder().decode(WorkflowSnapshot.self, from: JSONEncoder().encode(snapshot))
        try write("source.swift", String(repeating: "x", count: 70000))
        let review = try frozen.reviewText(since: base)
        for term in ["added", "deleted", "removed", "replacement", "\"line\":\"2\""] {
            #expect(review.contains(term))
        }
        #expect(!review.contains("\"new\":\"hidden"))
        #expect(!review.contains("Secrets.swift"))
        #expect(!review.contains("link.swift"))
        #expect(!review.contains("binary.c"))
        let large = try WorkflowSnapshot.capture(root: root)
        #expect(throws: (any Error).self) { try large.reviewText(since: base) }
    }
}
