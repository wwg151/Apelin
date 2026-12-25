import Foundation

/// Keep replies at their original positions. Only the live preview moves
/// next to the disclosure, using one ID across all segments of the turn.
enum ChatProcessPresentation {
    static func rows(_ items: [ChatMessage], isExpanded: (UUID) -> Bool) -> [ChatMessage] {
        var visible: [ChatMessage] = []
        var folded = false
        var previewIndex: Int?
        for var item in items where !item.role.isApproval {
            if let running = item.turnRunning, let turn = item.turnMessageID {
                folded = !isExpanded(turn)
                visible.append(item)
                previewIndex = folded && running ? visible.count : nil
                continue
            }
            if item.startsTurn || item.isQueued {
                folded = false
                previewIndex = nil
            }
            if item.role.isActivity, let turn = item.turnMessageID {
                if folded {
                    guard let previewIndex else { continue }
                    item.foldsProcessSteps = true
                    item.banner = item.banner ?? item.trace.last { $0.role == .tool }?.banner
                    guard ChatActivityContent.hasContent(item) else { continue }
                    item.id = ChatTranscript.processID(turn)
                    if visible.indices.contains(previewIndex), visible[previewIndex].foldsProcessSteps {
                        visible[previewIndex] = item
                    } else {
                        visible.insert(item, at: previewIndex)
                    }
                    continue
                }
                guard ChatActivityContent.hasContent(item) else { continue }
                item.activityJoinsPrevious = visible.last.map {
                    !$0.isTurnHeader && $0.role.isActivity && $0.turnMessageID == turn
                } ?? false
            }
            visible.append(item)
        }
        return visible
    }
}
