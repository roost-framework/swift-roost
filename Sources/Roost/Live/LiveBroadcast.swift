import Foundation
import Logging

/// The PubSub topic every live broadcast travels on, as channels use one topic per router.
let liveBroadcastTopic = "roost.live"

/// A stable type tag for messages that cross process or module boundaries.
///
/// Give private or nested private types an explicit name. Swift may include a
/// process-specific address in their reflected name. Use a distinct, versioned
/// name for each incompatible payload, for example "bookmarks.changed.v1".
public protocol LiveBroadcastMessage: Codable, Sendable {
    static var broadcastName: String { get }
}

func liveBroadcastName<Info>(_ type: Info.Type) -> String {
    guard let named = type as? any LiveBroadcastMessage.Type else { return String(reflecting: type) }
    let name = named.broadcastName
    precondition(!name.isEmpty, "A live broadcast name must not be empty")
    return "named:" + name
}

extension RoostPubSub {
    /// Sends `info` to the live pages that listen to `topic`, on every server
    /// that shares this PubSub. Skips the page whose handler is running.
    ///
    /// A context broadcasts after a write, without knowing which pages listen:
    ///
    /// ```swift
    /// await pubSub.broadcast(BookmarkEvent.changed, to: "bookmarks:\(reader.userID)")
    /// ```
    ///
    /// The pages that ``live(_:_:title:capacity:lifetime:authorize:)`` serves
    /// receive it in ``LivePage/handleInfo(_:state:conn:)`` when their `Info`
    /// is the type of `info`; pages of another `Info` ignore it. The message
    /// travels as JSON, tagged with the type's full name or its explicit
    /// ``LiveBroadcastMessage/broadcastName``. Receivers drop undecodable messages.
    /// Returns once the PubSub has published the message, without waiting for
    /// the pages. A failed publish is logged.
    public func broadcast<Info: Codable & Sendable>(_ info: Info, to topic: String) async {
        do {
            let json = try JSONEncoder().encode(info)
            try await broadcast(liveBroadcastTopic, event: "info", payload: [
                "topic": topic, "type": liveBroadcastName(Info.self),
                "info": String(decoding: json, as: UTF8.self), "sender": LiveRequest.instance ?? "",
            ])
        } catch {
            Logger(label: "roost.live").error("Live page couldn't publish a broadcast", metadata: [
                "topic": .string(topic), "error": .string(String(describing: error)),
            ])
        }
    }
}
