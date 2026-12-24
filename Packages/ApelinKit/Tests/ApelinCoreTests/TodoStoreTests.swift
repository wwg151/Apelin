import ApelinCore
import Foundation
import XCTest

final class TodoStoreTests: XCTestCase {
    func testRoundTripAndSessionIsolation() throws {
        try withTempDir { root in
            let store = TodoStore(root: root)
            XCTAssertEqual(try store.readList(for: "a"), TodoList())
            let list = TodoList(items: [
                TodoRecord(title: "First", status: .completed, sessionID: "a"),
                TodoRecord(title: "Second", status: .inProgress, sessionID: "a"),
                TodoRecord(title: "Third", status: .blocked, sessionID: "a"),
            ])
            try store.write(list, for: "a")
            try store.replace([TodoRecord(title: "Other", status: .blocked, sessionID: "b")], for: "b")
            let reopened = TodoStore(root: root)
            let saved = try reopened.readList(for: "a")
            XCTAssertEqual(saved, list)
            XCTAssertEqual(try reopened.snapshot(for: ["a", "missing"]), ["a": list, "missing": TodoList()])
            XCTAssertEqual(saved.fraction, 0.5)
            XCTAssertNil(try reopened.readList(for: "b").fraction)
            try reopened.remove(for: "b")
            XCTAssertEqual(try store.readList(for: "b"), TodoList())
            XCTAssertEqual(try store.readList(for: "a"), list)
        }
    }

    func testUnreadableListSurvivesAnotherWrite() throws {
        try withTempDir { root in
            let store = TodoStore(root: root)
            try Data(#"{"lists":{"bad":{"items":42}}}"#.utf8).write(to: root.appendingPathComponent("Todos.json"))
            XCTAssertThrowsError(try store.readList(for: "bad"))
            XCTAssertEqual(store.list(for: "bad"), TodoList())
            XCTAssertEqual(try store.snapshot(for: ["bad", "other"]), ["other": TodoList()])
            try store.write(TodoList(), for: "other")
            XCTAssertThrowsError(try store.readList(for: "bad"))
        }
    }
}
