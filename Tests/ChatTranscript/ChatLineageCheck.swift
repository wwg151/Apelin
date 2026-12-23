import ApelinCore
import ApelinProtocol
import Foundation

/// Delegated lineage is restored only from what a record or the host proves:
/// saved opener events and the host's session list, never from a title.
func checkChatLineage() {
    func chat(_ title: String, _ project: String?, id: UUID = UUID(), parent: UUID? = nil, relationship: ChatRelationship? = nil) -> ChatSummary {
        var summary = ChatSummary(title: title, lastInteraction: Date(timeIntervalSince1970: 1), projectName: project)
        summary.id = id
        summary.parentChatID = parent
        summary.relationship = relationship
        return summary
    }
    func record(_ summary: ChatSummary, session: String?, events: [TaskEvent] = []) -> ChatRecord {
        ChatRecord(summary: summary, sessionID: session, events: events)
    }
    func openedEvent(_ session: String) -> [TaskEvent] {
        [TaskEvent(seq: EventSeq(1), kind: AgentConversations.openedEventKind, payload: .object(["sessionID": .string(session)]))]
    }

    // A record saved before lineage keeps none of it; the new fields round-trip.
    let legacy = Data(#"{"id":"1B4E28BA-2FA1-11D2-883F-0016D3CCA427","title":"Old","updated":0,"isPinned":false,"isWorking":false}"#.utf8)
    guard let legacySummary = try? JSONDecoder().decode(ChatSummary.self, from: legacy) else {
        preconditionFailure("a record saved before lineage still reads")
    }
    precondition(legacySummary.parentChatID == nil && legacySummary.relationship == nil)
    let saved = chat("Docs", "Clock", parent: UUID(), relationship: .derived)
    guard let encoded = try? JSONEncoder().encode(saved),
          let readBack = try? JSONDecoder().decode(ChatSummary.self, from: encoded)
    else { preconditionFailure("a record with lineage round-trips") }
    precondition(readBack.parentChatID == saved.parentChatID && readBack.relationship == .derived)

    // An edge stays inside one project and never closes a cycle.
    let parentID = UUID()
    let child = chat("Docs", "Clock")
    var summaries: [UUID: ChatSummary] = [parentID: chat("Plan", "Clock", id: parentID)]
    precondition(ChatLineage.canAttach(child, to: summaries[parentID]!, summaries: summaries))
    precondition(!ChatLineage.canAttach(child, to: child, summaries: [child.id: child]), "never its own parent")
    let far = chat("Plan", "Docs", id: parentID)
    precondition(!ChatLineage.canAttach(child, to: far, summaries: [far.id: far]), "never another project")
    let temporary = chat("Docs", nil)
    precondition(!ChatLineage.canAttach(temporary, to: temporary, summaries: [:]), "a temporary chat has no project to share")
    let grandparent = chat("Root", "Clock")
    let middle = chat("Middle", "Clock", parent: grandparent.id, relationship: .derived)
    let last = chat("Last", "Clock", parent: middle.id, relationship: .derived)
    summaries = [grandparent.id: grandparent, middle.id: middle, last.id: last]
    precondition(!ChatLineage.canAttach(grandparent, to: last, summaries: summaries), "never below its own delegate")

    let openerSession = UUID().uuidString.lowercased()
    let childSession = UUID().uuidString.lowercased()
    let opener = chat("Plan", "Clock")
    let openerRecord = record(opener, session: openerSession, events: openedEvent(childSession))
    let childSummary = chat("Docs", "Clock")
    let childRecord = record(childSummary, session: childSession)
    var loaded = [opener.id: openerRecord, childSummary.id: childRecord]
    var changed = ChatAdoption.restoreLineage(in: &loaded)
    precondition(changed == [childSummary.id], "one edge is restored from the saved event: \(changed)")
    precondition(loaded[childSummary.id]?.summary.parentChatID == opener.id)
    precondition(loaded[childSummary.id]?.summary.relationship == .derived)
    let settled = loaded
    precondition(ChatAdoption.restoreLineage(in: &loaded).isEmpty, "a record already in place is left alone")
    precondition(loaded[childSummary.id]?.summary == settled[childSummary.id]?.summary)
    precondition(loaded[opener.id]?.summary == settled[opener.id]?.summary)

    // A launch can supply what it scanned while the opener's events stay on disk.
    var unscanned = [opener.id: record(opener, session: openerSession), childSummary.id: childRecord]
    precondition(ChatAdoption.restoreLineage(in: &unscanned).isEmpty)
    var scanned = [opener.id: record(opener, session: openerSession), childSummary.id: childRecord]
    let fromScan = ChatAdoption.restoreLineage(in: &scanned, opened: [opener.id: openedEvent(childSession)])
    precondition(fromScan == [childSummary.id], "an edge restores from the scan alone: \(fromScan)")
    precondition(scanned[childSummary.id]?.summary.parentChatID == opener.id)

    // Two openers claiming one child prove nothing.
    let other = chat("Docs", "Clock")
    var conflicting = [
        opener.id: openerRecord,
        other.id: record(other, session: UUID().uuidString.lowercased(), events: openedEvent(childSession)),
        childSummary.id: childRecord,
    ]
    precondition(ChatAdoption.restoreLineage(in: &conflicting).isEmpty, "conflicting evidence leaves the child unrelated")

    // A session id two records share is ambiguous.
    let third = chat("Other", "Clock")
    var ambiguous = [
        opener.id: openerRecord,
        childSummary.id: childRecord,
        third.id: record(third, session: childSession),
    ]
    precondition(ChatAdoption.restoreLineage(in: &ambiguous).isEmpty, "an ambiguous session id makes no edge")

    // A title is never evidence of a parent.
    let orphan = chat("Fork of Plan", "Clock")
    var guessed = [opener.id: record(opener, session: openerSession), orphan.id: record(orphan, session: UUID().uuidString.lowercased())]
    precondition(ChatAdoption.restoreLineage(in: &guessed).isEmpty, "a title never names a parent")
    precondition(guessed[orphan.id]?.summary.parentChatID == nil)

    func listed(_ session: String, parent: String?, project: String? = nil, state: TaskState = .running) -> AgentSessionSummary {
        var summary = AgentSessionSummary(
            sessionID: session, task: TaskHandle(taskID: TaskID("child-task"), kind: .agent),
            title: "Docs", state: state, updatedAt: Date(timeIntervalSince1970: 9), parentSessionID: parent,
        )
        summary.projectName = project
        return summary
    }
    let silentOpener = record(opener, session: openerSession)
    var fromHost = [opener.id: silentOpener, childSummary.id: childRecord]
    changed = ChatAdoption.restoreLineage(in: &fromHost, sessions: [listed(childSession, parent: openerSession)])
    precondition(changed == [childSummary.id], "the host's list restores the edge: \(changed)")
    precondition(fromHost[childSummary.id]?.summary.parentChatID == opener.id)

    var ended = [opener.id: silentOpener, childSummary.id: childRecord]
    precondition(!ChatAdoption.restoreLineage(in: &ended, sessions: [listed(childSession, parent: openerSession, state: .succeeded)]).isEmpty,
                 "an ended session's opener is still evidence")

    var elsewhere = [opener.id: silentOpener, childSummary.id: childRecord]
    precondition(ChatAdoption.restoreLineage(in: &elsewhere, sessions: [listed(childSession, parent: openerSession, project: "Docs")]).isEmpty,
                 "a session in another project makes no edge")

    // Evidence pointing both ways must not close a cycle.
    let loopSessionA = UUID().uuidString.lowercased()
    let loopSessionB = UUID().uuidString.lowercased()
    let roundA = chat("A", "Clock"), roundB = chat("B", "Clock")
    var cycle: [UUID: ChatRecord] = [
        roundA.id: record(roundA, session: loopSessionA, events: openedEvent(loopSessionB)),
        roundB.id: record(roundB, session: loopSessionB, events: openedEvent(loopSessionA)),
    ]
    ChatAdoption.restoreLineage(in: &cycle)
    let aParent = cycle[roundA.id]?.summary.parentChatID
    let bParent = cycle[roundB.id]?.summary.parentChatID
    precondition((aParent == nil) != (bParent == nil), "only one of the two edges is made")
    var walked: Set<UUID> = []
    var current: UUID? = roundA.id
    while let id = current, walked.insert(id).inserted {
        current = cycle[id]?.summary.parentChatID
    }
    precondition(walked.count <= 2 && current == nil, "the restored graph is acyclic")

    // An agent's open is a derived edge in its own project only.
    let openedPayload: JSONValue = .object([
        "sessionID": .string(childSession),
        "task": .object(["taskID": .string("child-task"), "kind": .string("agent")]),
        "title": .string("Docs"),
    ])
    let adopted = ChatAdoption.record(opened: openedPayload, parent: openerRecord, records: [openerRecord])
    precondition(adopted?.summary.parentChatID == opener.id && adopted?.summary.relationship == .derived)
    var farOpened = openedPayload
    if case var .object(fields) = farOpened {
        fields["projectName"] = .string("Docs")
        farOpened = .object(fields)
    }
    let acrossProjects = ChatAdoption.record(opened: farOpened, parent: openerRecord, records: [openerRecord])
    precondition(acrossProjects?.summary.projectName == "Docs" && acrossProjects?.summary.parentChatID == nil,
                 "an open in another project makes no sidebar edge")

    // Records adopted from the host list or a link also carry their opener.
    let missedSession = UUID().uuidString.lowercased()
    let missed = ChatAdoption.record(session: listed(missedSession, parent: openerSession), records: [openerRecord])
    precondition(missed?.summary.parentChatID == opener.id && missed?.summary.relationship == .derived)
    let linked = ChatAdoption.record(linked: listed(missedSession, parent: openerSession, state: .succeeded), projectName: "Clock", records: [openerRecord])
    precondition(linked?.summary.parentChatID == opener.id && linked?.summary.relationship == .derived)
    let linkedFar = ChatAdoption.record(linked: listed(missedSession, parent: openerSession, state: .succeeded), projectName: "Docs", records: [openerRecord])
    precondition(linkedFar?.summary.parentChatID == nil, "a link into another project makes no sidebar edge")
    let general = ChatSummary(title: "General", lastInteraction: Date(), projectName: nil)
    let temporaryOpen = ChatAdoption.record(opened: openedPayload, parent: record(general, session: UUID().uuidString.lowercased()), records: [])
    precondition(temporaryOpen == nil || temporaryOpen?.summary.parentChatID == nil)

    print("ok: delegated lineage is restored only from what a record proves, within one project and acyclic")
}
