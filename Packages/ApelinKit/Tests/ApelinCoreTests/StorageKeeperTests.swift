import ApelinCore
import Foundation
import XCTest

final class StorageKeeperTests: XCTestCase {
    func testRecentChildProtectsWholeBuild() throws {
        try withTempDir { root in
            let fm = FileManager.default
            let data = DataFolder(root: root)
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let old = now.addingTimeInterval(-7200)
            let build = root.appendingPathComponent("Builds/active")
            try fm.createDirectory(at: build, withIntermediateDirectories: true)
            let sibling = build.appendingPathComponent("first")
            let recent = build.appendingPathComponent("last")
            let expired = root.appendingPathComponent("Builds/expired")
            for file in [sibling, recent, expired] {
                try Data([1, 2, 3]).write(to: file)
            }
            for url in [sibling, expired, build] {
                try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
            }
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-3599)], ofItemAtPath: recent.path)
            XCTAssertEqual(try StorageKeeper.purge(.builds, data: data, now: now), 3)
            XCTAssertFalse(fm.fileExists(atPath: expired.path))
            XCTAssertTrue(fm.fileExists(atPath: sibling.path))
            XCTAssertTrue(fm.fileExists(atPath: recent.path))
            XCTAssertEqual(try StorageKeeper.purge(.builds, data: data, now: now.addingTimeInterval(1)), 6)
            XCTAssertFalse(fm.fileExists(atPath: build.path))
        }
    }

    func testSessionsLinkCannotClearChats() throws {
        try withTempDir { root in
            let fm = FileManager.default
            let chats = root.appendingPathComponent("Chats")
            try fm.createDirectory(at: chats, withIntermediateDirectories: false)
            let entry = chats.appendingPathComponent("keep.json")
            try Data([1]).write(to: entry)
            try fm.createSymbolicLink(at: root.appendingPathComponent("sessions"), withDestinationURL: chats)
            let data = DataFolder(root: root)
            XCTAssertThrowsError(try StorageKeeper.clearSessions(data: data))
            XCTAssertThrowsError(try StorageKeeper.purge(.chats, data: data))
            XCTAssertEqual(try Data(contentsOf: entry), Data([1]))
        }
    }
}
