import ApelinCore
import ApelinProtocol
import Foundation

/// Adopts agent-opened or deep-linked sessions into sidebar `ChatRecord` entries.
///
/// A delegated conversation is a sidebar child of its opener when both are
/// in the same project. That edge is presentation only; it never changes the
/// host's authorization lineage.
enum ChatAdoption {
    static func record(opened payload: JSONValue?, parent: ChatRecord, records: [ChatRecord], now: Date = Date()) -> ChatRecord? {
        guard let project = payload?["projectName"]?.stringValue ?? parent.summary.projectName,
              let sessionID = payload?["sessionID"]?.stringValue, UUID(uuidString: sessionID) != nil,
              let task = try? payload?["task"]?.decode(TaskHandle.self), task.kind == .agent
        else { return nil }
        return makeRecord(
            sessionID: sessionID, task: task, project: project,
            title: title(payload?["title"]?.stringValue, prompt: payload?["prompt"]?.stringValue),
            isWorking: true, parent: parent.summary,
            provider: payload?["provider"]?.stringValue.flatMap(AgentProvider.init(rawValue:)),
            model: payload?["model"]?.stringValue, groupID: payload?["modelGroupID"]?.stringValue, records: records, now: now,
        )
    }

    static func record(session: AgentSessionSummary, records: [ChatRecord], now: Date = Date()) -> ChatRecord? {
        guard let parentID = session.parentSessionID, !session.state.isTerminal,
              let parent = records.first(where: { $0.sessionID == parentID }),
              let project = session.projectName ?? parent.summary.projectName
        else { return nil }
        return makeRecord(
            sessionID: session.sessionID, task: session.task, project: project,
            title: title(session.title, prompt: nil), isWorking: false, parent: parent.summary,
            provider: session.provider, model: session.model, groupID: session.modelGroupID, records: records, now: now,
        )
    }

    /// The record for a conversation a chat channel opened, which no chat
    /// of the app's did: it is listed in its own project (General Chat when
    /// it has none) and followed like any other, so a conversation held from
    /// a phone can be read here.
    static func record(channel session: AgentSessionSummary, records: [ChatRecord], now: Date = Date()) -> ChatRecord? {
        guard session.parentSessionID == nil, session.origin != nil,
              !records.contains(where: { $0.sessionID == session.sessionID })
        else { return nil }
        return ChatRecord(
            summary: ChatSummary(
                title: title(session.title, prompt: nil),
                lastInteraction: now,
                projectName: session.projectName,
                isWorking: !session.state.isTerminal,
                modelProvider: session.provider, modelName: session.model, modelGroupID: session.modelGroupID,
            ),
            sessionID: session.sessionID,
            task: session.task,
        )
    }

    static func record(linked session: AgentSessionSummary, projectName: String, records: [ChatRecord], now: Date = Date()) -> ChatRecord? {
        let parent = session.parentSessionID.flatMap { parentID in records.first { $0.sessionID == parentID } }
        return makeRecord(
            sessionID: session.sessionID, task: session.task, project: projectName,
            title: title(session.title, prompt: nil), isWorking: !session.state.isTerminal, parent: parent?.summary,
            provider: session.provider, model: session.model, groupID: session.modelGroupID, records: records, now: now,
        )
    }

    private static func makeRecord(
        sessionID: String, task: TaskHandle, project: String, title: String, isWorking: Bool, parent: ChatSummary? = nil,
        provider: AgentProvider?, model: String?, groupID: String?, records: [ChatRecord], now: Date,
    ) -> ChatRecord? {
        guard !records.contains(where: { $0.sessionID == sessionID }) else { return nil }
        var adopted = summary(title: title, project: project, parent: parent, now: now, isWorking: isWorking)
        if provider == nil, model == nil, let parent {
            adopted.adoptModel(provider: parent.modelProvider, model: parent.modelName, groupID: parent.modelGroupID)
        } else {
            adopted.adoptModel(provider: provider, model: model, groupID: groupID)
        }
        return ChatRecord(
            summary: adopted,
            sessionID: sessionID, task: task,
        )
    }

    /// Cross-project opens still belong to their target project, but do not
    /// make a sidebar edge across project roots. This changes no host lineage.
    private static func summary(title: String, project: String, parent: ChatSummary?, now: Date, isWorking: Bool = false) -> ChatSummary {
        var summary = ChatSummary(title: title, lastInteraction: now, projectName: project, isWorking: isWorking)
        if let parent, parent.projectName == project {
            summary.parentChatID = parent.id
            summary.relationship = .derived
        }
        return summary
    }

    /// Repairs only metadata on records already present. Never resurrects a
    /// deleted chat, rewrites an explicit relationship, or guesses from a title.
    /// Conflicting evidence and ambiguous session IDs are left alone. Ended
    /// sessions can still supply evidence for saved records.
    @discardableResult
    static func restoreLineage(
        in records: inout [UUID: ChatRecord], sessions: [AgentSessionSummary] = [],
        opened: [UUID: [TaskEvent]] = [:],
    ) -> Set<UUID> {
        var sessionChats: [UUID: Set<UUID>] = [:]
        for record in records.values {
            if let session = record.sessionID.flatMap(UUID.init(uuidString:)) {
                sessionChats[session, default: []].insert(record.summary.id)
            }
        }
        func chatID(_ session: String?) -> UUID? {
            guard let session = session.flatMap(UUID.init(uuidString:)),
                  let ids = sessionChats[session], ids.count == 1 else { return nil }
            return ids.first
        }
        var candidates: [UUID: Set<UUID>] = [:]
        for parent in records.values {
            // A chat whose history is not in memory supplies the events that
            // opened another from its file's scan (`opened`).
            let events = parent.events.isEmpty ? opened[parent.summary.id] ?? [] : parent.events
            for event in events where event.kind == AgentConversations.openedEventKind {
                guard let childID = chatID(event.payload?["sessionID"]?.stringValue),
                      let child = records[childID],
                      event.payload?["projectName"]?.stringValue.map({ $0 == child.summary.projectName }) ?? true
                else { continue }
                candidates[childID, default: []].insert(parent.summary.id)
            }
        }
        for session in sessions {
            guard let childID = chatID(session.sessionID), let parentID = chatID(session.parentSessionID),
                  session.projectName.map({ $0 == records[childID]?.summary.projectName }) ?? true
            else { continue }
            candidates[childID, default: []].insert(parentID)
        }
        var changed: Set<UUID> = []
        var summaries = records.mapValues(\.summary)
        for childID in candidates.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let parents = candidates[childID], parents.count == 1, let parentID = parents.first,
                  var child = summaries[childID], let parent = summaries[parentID],
                  child.parentChatID == nil, child.relationship == nil,
                  ChatLineage.canAttach(child, to: parent, summaries: summaries)
            else { continue }
            child.parentChatID = parentID
            child.relationship = .derived
            summaries[childID] = child
            records[childID]?.summary = child
            changed.insert(childID)
        }
        return changed
    }

    static func title(_ title: String?, prompt: String?) -> String {
        for text in [title, prompt] {
            let line = text?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(80))
            }
        }
        return ""
    }
}
