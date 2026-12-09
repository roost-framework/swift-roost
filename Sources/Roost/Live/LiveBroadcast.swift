import Foundation
import Logging

/// The PubSub topic every live broadcast travels on, as channels use one topic per router.
let liveBroadcastTopic = "roost.live"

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
    /// travels as JSON, tagged with the type's full name, so servers running
    /// different versions of the type drop the messages they can't decode.
    /// Returns once the PubSub has published the message, without waiting for
    /// the pages. A failed publish is logged.
    public func broadcast<Info: Codable & Sendable>(_ info: Info, to topic: String) async {
        do {
            let json = try JSONEncoder().encode(info)
            try await broadcast(liveBroadcastTopic, event: "info", payload: [
                "topic": topic, "type": String(reflecting: Info.self),
                "info": String(decoding: json, as: UTF8.self), "sender": LiveRequest.instance ?? "",
            ])
        } catch {
            Logger(label: "roost.live").error("Live page couldn't publish a broadcast", metadata: [
                "topic": .string(topic), "error": .string(String(describing: error)),
            ])
        }
    }
}
