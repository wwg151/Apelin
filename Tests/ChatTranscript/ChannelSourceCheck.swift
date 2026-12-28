import ApelinProtocol
import Foundation

func checkChannelConversationSource() {
    let ask = event(1, "approvalRequested", [
        "approvalID": .string("q"), "tool": .string(AgentToolName.questionAsk.rawValue),
        "detail": jsonValue(#"{"question":{"question":"Which?","multiple":false,"options":[{"label":"A"},{"label":"B"}]}}"#),
    ])
    guard var row = transcript([ask]).messages.first(where: { $0.question != nil }) else {
        preconditionFailure("missing question")
    }
    check(row.approvalTitle == "Which?" && row.approvalDetail == "A\nB")
    check(TraceStep(row).subtitle == String(localized: "Answer Needed"))
    row.role = .approval(.approve)
    check(TraceStep(row).subtitle == String(localized: "Answered"))
    row.role = .approval(.deny)
    check(TraceStep(row).subtitle == String(localized: "Skipped"))
    let fromPhone = UUID()
    let weChat = ChatTranscript.sourceLine(ChatChannel.weChat)
    precondition(weChat == ChatTranscript.senderLine(String(localized: "WeChat")),
                 "WeChat is named as Settings names it")
    let qq = ChatTranscript.sourceLine(ChatChannel.qq)
    precondition(qq == ChatTranscript.senderLine(String(localized: "QQ ClawBot")),
                 "QQ is named as Settings names it")
    precondition(ChatTranscript.sourceLine("matrix") == nil, "an unknown channel names nothing")
    let waitingPhone = transcript([event(1, "queued", [
        "id": .string(fromPhone.uuidString), "text": .string("From the phone"),
        "source": .string(ChatChannel.weChat),
    ])])
    precondition(waitingPhone.messages.isEmpty && waitingPhone.pendingQueue.messages.first?.id == fromPhone
                    && waitingPhone.pendingQueue.messages.first?.source == ChatChannel.weChat,
                 "the queue preserves the source until delivery")
    check(waitingPhone.turnRows.first?.sender == weChat && waitingPhone.turnRows.first?.isQueued == true)
    let answeredPhone = transcript([
        event(1, "prompt", [
            "id": .string(fromPhone.uuidString), "text": .string("From the phone"),
            "source": .string(ChatChannel.qq),
        ]),
    ])
    precondition(answeredPhone.messages.first { $0.id == fromPhone }?.sender == qq
                    && answeredPhone.messages.first { $0.id == fromPhone }?.isQueued == false,
                 "and keeps the mark once its turn runs")
    let stranger = transcript([event(1, "prompt", [
        "id": .string(fromPhone.uuidString), "text": .string("Elsewhere"), "source": .string("matrix"),
    ])])
    precondition(stranger.messages.first { $0.id == fromPhone }?.sender == nil,
                 "an unknown channel names nothing over the bubble")
    print("ok: channel conversation source marks")
}
