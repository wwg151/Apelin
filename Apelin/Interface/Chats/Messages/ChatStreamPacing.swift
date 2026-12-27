import Foundation

/// One time base per label. Litext spaces clusters within a batch, but two
/// singletons have zero stagger and a full delay window can collapse the next
/// batch. Reserve a slot even for one cluster and speed up the whole queue
/// rather than squeezing only its newest arrivals into the remaining time.
struct ChatRevealClock {
    static let interval: TimeInterval = 0.024
    static let batchLimit = 128
    private(set) var now: TimeInterval = 0
    private var next: TimeInterval = 0
    private var lastFrame: TimeInterval?
    private var extraSpeed = 0.0

    mutating func advance(to time: TimeInterval) {
        let previous = lastFrame ?? time
        lastFrame = max(previous, time)
        // A frame target can be ahead of the timestamp of the next text change.
        let elapsed = max(0, time - previous)
        guard elapsed > 0 else { return }
        // Keep short chunks at reading speed. Integrate a gradual change of
        // speed so a large arrival doesn't spend its catch-up on the first frame.
        let backlog = next - now
        // At 60 Hz keep ordinary bursts below one new cluster per frame.
        // Only a queue longer than 64 clusters needs faster catch-up.
        let normal = min(0.42, max(0, backlog - 0.40) / 0.32)
        let target = normal + max(0, backlog - 64 * Self.interval) / 0.23
        let response = 0.12
        let blend = 1 - exp(-elapsed / response)
        now += elapsed * (1 + target) + (extraSpeed - target) * response * blend
        extraSpeed += (target - extraSpeed) * blend
        if now >= next { extraSpeed = 0 }
    }

    mutating func reserve(_ count: Int) -> TimeInterval {
        guard count > 0 else { return now }
        let start = max(now, next)
        next = start + Double(min(count, Self.batchLimit)) * Self.interval
        return start
    }
}

/// How often a thought the model is still writing is drawn again.
///
/// An opened thought is one label holding all of it, and the model writes it a
/// token at a time: redrawing and measuring the whole text on every event of a
/// long run is what made an opened thought stutter. The row that draws it and
/// the list's height measurement ask this same clock, keyed by the step, so
/// what is measured is what is drawn — a little behind the stream, never ahead
/// of the row, which would clip it.
@MainActor
enum ChatStreamPacing {
    /// Between two drawings of a thought still being written: long enough to
    /// keep the label's layout off the stream's path, short enough to read as
    /// writing.
    static let interval: TimeInterval = 0.3

    /// How much of a thought still being written its text draws: the newest
    /// of it, which is what a reader watching a run wants, and never a label
    /// whose layout grows with the run. The whole of it is drawn once it has
    /// stopped. A label of this length lays out in a couple of milliseconds on
    /// the device; the six thousand it used to be cost five times that on
    /// every tick, which is what a reader felt as a stutter while scrolling.
    static let streamingLength = 1600

    /// What a shortened text starts with.
    static let mark = "…"

    private struct Drawn {
        var text: String
        var at: Date
    }

    private static var drawn: [UUID: Drawn] = [:]
    /// Past this many the older entries go: only the thoughts of a run still
    /// being written are worth keeping.
    private static let capacity = 64

    /// What step `id` draws now: its text whole once the thought has stopped,
    /// else the end of it as of the last drawing, advanced at most every
    /// `interval` and at most `streamingLength` long.
    static func text(of id: UUID, newest: String, streaming: Bool, now: Date = Date()) -> String {
        guard streaming else {
            drawn[id] = nil
            return newest
        }
        if let entry = drawn[id], now.timeIntervalSince(entry.at) < interval {
            return entry.text
        }
        let text = shortened(newest)
        if drawn.count >= capacity {
            forgetOlder(than: now.addingTimeInterval(-interval * 20))
        }
        drawn[id] = Drawn(text: text, at: now)
        return text
    }

    /// Forget what was drawn: the conversation on screen has changed.
    static func forget() {
        drawn.removeAll(keepingCapacity: true)
    }

    /// The newest `streamingLength` characters of `newest`, marked when any
    /// were left out.
    private static func shortened(_ newest: String) -> String {
        let tail = newest.suffix(streamingLength)
        guard tail.startIndex != newest.startIndex else { return newest }
        return mark + tail
    }

    private static func forgetOlder(than date: Date) {
        drawn = drawn.filter { $0.value.at >= date }
        if drawn.count >= capacity {
            drawn.removeAll(keepingCapacity: true)
        }
    }
}
