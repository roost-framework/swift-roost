import Foundation
import Logging
import Nexus
import ServiceLifecycle

/// The live pages one app pipeline serves. It delivers the broadcasts of its
/// PubSub to them, closes a session's pages, and stops their hosts.
package final class LiveRegistry: Service, @unchecked Sendable {
    private struct Page: Sendable {
        /// The full name of the page's `Info`, which a broadcast's tag must match.
        let type: String
        let deliver: @Sendable (_ json: Data, _ topic: String, _ sender: String) -> Void
        let invalidate: @Sendable (Connection) async -> Void
        let shutdown: @Sendable () async -> Void
    }

    private let pubSub: any RoostPubSub
    private let lock = NSLock()
    private var pages: [Page] = []
    private var subscription: SubscriptionToken?

    package init(pubSub: any RoostPubSub) {
        self.pubSub = pubSub
        let token = pubSub.subscribe(liveBroadcastTopic) { [weak self] message in self?.receive(message) }
        lock.withLock { subscription = token }
    }

    func register<View: LivePage>(_ route: LiveRoute<View>) where View.Info: Codable {
        let page = Page(type: String(reflecting: View.Info.self), deliver: { json, topic, sender in
            guard let info = try? JSONDecoder().decode(View.Info.self, from: json) else {
                Logger(label: "roost.live").error("Live page couldn't decode a broadcast", metadata: ["topic": .string(topic)])
                return
            }
            route.deliver(info, to: topic, except: sender)
        }, invalidate: { await route.invalidate($0) }, shutdown: { await route.shutdown() })
        lock.withLock { pages.append(page) }
    }

    private func receive(_ message: PubSubMessage) {
        guard let topic = message.payload["topic"] as? String, let type = message.payload["type"] as? String,
              let json = message.payload["info"] as? String, let sender = message.payload["sender"] as? String else { return }
        for page in lock.withLock({ pages }) where page.type == type {
            page.deliver(Data(json.utf8), topic, sender)
        }
    }

    /// Closes the pages the session of `conn` opened, including their streams.
    func invalidate(_ conn: Connection) async {
        for page in lock.withLock({ pages }) { await page.invalidate(conn) }
    }

    package func shutdown() async {
        if let subscription = lock.withLock({ subscription }) { pubSub.unsubscribe(subscription) }
        for page in lock.withLock({ pages }) { await page.shutdown() }
    }

    package func run() async throws {
        do { try await gracefulShutdown() }
        catch { await shutdown(); throw error }
        await shutdown()
    }
}

/// The registry of the app's pipeline, which ``Nexus/Connection/invalidateLivePages()`` reaches.
enum LiveRegistryKey: AssignKey {
    typealias Value = LiveRegistry
}
