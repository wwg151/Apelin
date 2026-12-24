@testable import ApelinAgentWorker
import ApelinProtocol
import Foundation
import KWWKAI
import Testing

@Suite("Model groups")
struct ModelGroupTests {
    static let a = WorkflowModel(provider: .openAI, model: "a")
    static let b = WorkflowModel(provider: .account(.openAI, 2), model: "b")

    @Test func schedule() throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let first = ModelGroupSchedule(root: home.dataRoot.url)
        let second = ModelGroupSchedule(root: home.dataRoot.url)
        var group = AgentModelGroup(name: "pair", members: [Self.a, Self.b, Self.a], strategy: .roundRobin)
        let now = Date()
        #expect(first.order(group, now: now) == [Self.a, Self.b])
        #expect(second.order(group, now: now) == [Self.b, Self.a])
        group.strategy = .fallback
        second.cool(Self.a, in: group, seconds: 12, now: now)
        #expect(first.order(group, now: now) == [Self.b])
        #expect(first.order(group, now: now.addingTimeInterval(13)) == [Self.a, Self.b])
        let missing = ModelGroupSchedule(root: home.home.appendingPathComponent("missing"))
        #expect(missing.order(group) == [Self.a, Self.b])
    }

    @Test func decisions() {
        for status in [401, 402, 403, 429] {
            let failure = ProviderFailure(message: "failed", httpStatus: status)
            #expect(GroupDecision.decide(failure, always: false, retries: 0, committed: false) == .advance(60))
        }
        let unavailable = ProviderFailure(message: "unavailable", httpStatus: 503)
        for attempt in [0, 1] {
            #expect(GroupDecision.decide(unavailable, always: false, retries: attempt, committed: false) == .retry)
        }
        #expect(GroupDecision.decide(unavailable, always: false, retries: 2, committed: false) == .advance(15))
        #expect(GroupDecision.decide(unavailable, always: true, retries: 0, committed: false) == .advance(15))
        #expect(GroupDecision.decide(unavailable, always: true, retries: 0, committed: true) == .stop)
        for error in [NSURLErrorCancelled, NSURLErrorServerCertificateUntrusted, NSURLErrorClientCertificateRejected] {
            let failure = ProviderFailure(message: "failed", transportDomain: NSURLErrorDomain, transportCode: error)
            #expect(GroupDecision.decide(failure, always: true, retries: 0, committed: false) == .stop)
        }
        let offline = ProviderFailure(message: "offline", transportDomain: NSURLErrorDomain, transportCode: NSURLErrorNotConnectedToInternet)
        #expect(GroupDecision.decide(offline, always: true, retries: 0, committed: false) == .offline)
        let safety = ProviderFailure(message: "content_filter", httpStatus: 403)
        #expect(GroupDecision.decide(safety, always: true, retries: 0, committed: false) == .stop)
    }

    @Test(arguments: [false, true]) func routed(partial: Bool) async throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let group = AgentModelGroup(name: "pair", members: [Self.a, Self.b])
        let requests = LockedBox<[String]>([])
        let route = GroupTurn(group: group, schedule: ModelGroupSchedule(root: home.dataRoot.url), network: NetworkPath { true }, resolve: { member in
            ResolvedProvider(model: Model(id: member.model, api: "test", provider: "test"), authResolver: { _, _ in
                ResolvedProviderAuth(token: member.provider.rawValue, scheme: .bearer)
            })
        }, send: { model, _, options in
            requests.withValue { $0.append(options?.apiKey ?? "missing") }
            let (stream, out) = AssistantMessageStream.makeStream()
            var message = AssistantMessage(content: [], api: model.api, provider: model.provider, model: model.id, stopReason: .stop)
            out.push(.start(partial: message))
            if model.id == "a" {
                if partial { out.push(.textDelta(contentIndex: 0, delta: "shown", partial: message)) }
                message.stopReason = .error
                message.failure = ProviderFailure(message: "rate limit", httpStatus: 429)
                out.push(.error(reason: .error, error: message))
            } else {
                out.push(.done(reason: .stop, message: message))
            }
            out.end(message)
            return stream
        })
        let stream = route.stream(Context(), options: StreamOptions(apiKey: "original"))
        for await _ in stream {}
        let final = await stream.result()
        if partial {
            #expect(final.failure?.shouldRetry == false)
            #expect(requests.withValue { $0 } == [Self.a.provider.rawValue])
        } else {
            #expect(final.model == "b")
            let continuation = route.stream(Context(), options: StreamOptions())
            for await _ in continuation {}
            #expect(requests.withValue { $0 } == [Self.a.provider.rawValue, Self.b.provider.rawValue, Self.b.provider.rawValue])
        }
    }
}
