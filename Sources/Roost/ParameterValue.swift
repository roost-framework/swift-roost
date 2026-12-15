import ESWLive
import Foundation
import Nexus

/// A type that Roost reads from a string: a path or query parameter, a live page's
/// parameter or URL, a live event's field, or a session value.
///
/// Roost makes `String`, `Int`, `Int64`, `Double`, `Bool` and `UUID` conform. An
/// enum whose raw values conform needs only to declare the conformance:
///
/// ```swift
/// enum Tab: String, ParameterValue {
///     case open, closed
/// }
///
/// let tab = location.value("tab", as: Tab.self) ?? .open
/// ```
///
/// The requirement is a static method rather than an initializer, so that `Int.init`
/// and `Tab.init` keep naming a single initializer, as in `.flatMap(Int.init)`.
public protocol ParameterValue: Sendable {
    /// Reads a value from its text, or returns nil when the text doesn't spell one.
    static func fromParameter(_ text: String) -> Self?
}

extension ParameterValue where Self: RawRepresentable, RawValue: ParameterValue {
    public static func fromParameter(_ text: String) -> Self? {
        RawValue.fromParameter(text).flatMap(Self.init(rawValue:))
    }
}

extension String: ParameterValue {
    public static func fromParameter(_ text: String) -> String? { text }
}

extension Int: ParameterValue {
    public static func fromParameter(_ text: String) -> Int? { Int(text) }
}

extension Int64: ParameterValue {
    public static func fromParameter(_ text: String) -> Int64? { Int64(text) }
}

extension Double: ParameterValue {
    public static func fromParameter(_ text: String) -> Double? { Double(text) }
}

extension Bool: ParameterValue {
    /// Reads `true`, `on` and `1` as true, and `false`, `off` and `0` as false, in
    /// any case, as forms decode a checkbox.
    public static func fromParameter(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "true", "on", "1": true
        case "false", "off", "0": false
        default: nil
        }
    }
}

extension UUID: ParameterValue {
    public static func fromParameter(_ text: String) -> UUID? { UUID(uuidString: text) }
}

// MARK: - Where strings come from

extension Connection {
    /// The path parameter `name` read as `type`, or nil when the path has none or it
    /// doesn't spell a `type`.
    ///
    /// ```swift
    /// guard let id = conn.param("id", as: UUID.self) else { ... }
    /// ```
    public func param<T: ParameterValue>(_ name: String, as type: T.Type = T.self) -> T? {
        params[name].flatMap(T.fromParameter)
    }

    /// The path parameter `name` read as `type`. A missing or invalid value throws a
    /// 400 error before the action queries the repository.
    ///
    /// ```swift
    /// let id: UUID = try conn.requireParam("id")
    /// let page = try conn.requireParam("page", as: Int.self)
    /// ```
    public func requireParam<T: ParameterValue>(_ name: String, as type: T.Type = T.self) throws -> T {
        guard let value = param(name, as: type) else {
            throw NexusHTTPError(.badRequest, message: "Invalid \(name)")
        }
        return value
    }

    /// The path parameter `name` as a UUID. A missing or invalid value throws a 400 error.
    ///
    /// `let id = try conn.requireParam("id")` reads a UUID; name another type with
    /// ``requireParam(_:as:)``.
    public func requireParam(_ name: String) throws -> UUID {
        try requireParam(name, as: UUID.self)
    }

    /// The session value `key` as `type`: the value itself when it was stored as one,
    /// or else its text read as one. Nil when the session has neither.
    ///
    /// ```swift
    /// let organization = conn.sessionValue("organization_id", as: UUID.self)
    /// ```
    public func sessionValue<T: ParameterValue>(_ key: String, as type: T.Type = T.self) -> T? {
        let stored: (any Sendable)? = sessionValue(key)
        return switch stored {
        case let value as T: value
        case let text as String: T.fromParameter(text)
        default: nil
        }
    }

    /// The ID of the authenticated user, read as `type`, or nil when no user is
    /// authenticated or the ID doesn't spell a `type`.
    ///
    /// ```swift
    /// guard let userID = conn.authenticatedUserID(as: UUID.self) else { return conn }
    /// ```
    public func authenticatedUserID<T: ParameterValue>(as type: T.Type) -> T? {
        authenticatedUserID.flatMap(T.fromParameter)
    }
}

extension LiveContext {
    /// The page's parameter `name` read as `type`, or nil when it has none or it
    /// doesn't spell a `type`. A path parameter wins over a query parameter of the
    /// same name.
    ///
    /// ```swift
    /// guard let id = context.parameter("id", as: UUID.self) else { ... }
    /// ```
    public func parameter<T: ParameterValue>(_ name: String, as type: T.Type = T.self) -> T? {
        parameters[name].flatMap(T.fromParameter)
    }
}

extension LiveLocation {
    /// The last value of the query parameter `key` read as `type`, or nil when the URL
    /// has none or it doesn't spell a `type`. A repeated parameter keeps its last
    /// value, as a request's `params` do.
    ///
    /// ```swift
    /// next.page = max(1, location.value("page", as: Int.self) ?? 1)
    /// ```
    public func value<T: ParameterValue>(_ key: String, as type: T.Type = T.self) -> T? {
        query[key]?.last.flatMap(T.fromParameter)
    }
}

extension LiveEvent {
    /// The last value of the field `key` read as `type`, or nil when the event has
    /// none or it doesn't spell a `type`. A checkbox sends a hidden `false` before
    /// its `true`, so the last value is the box's state.
    ///
    /// ```swift
    /// guard let id = event.value("id", as: UUID.self) else { return state }
    /// ```
    public func value<T: ParameterValue>(_ key: String, as type: T.Type = T.self) -> T? {
        values[key]?.last.flatMap(T.fromParameter)
    }
}
