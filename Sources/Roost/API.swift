import Foundation
import HTTPTypes
import Nexus

// MARK: - Error format

/// The format of the error responses Roost writes for a request.
enum ErrorFormatKey: AssignKey {
    typealias Value = Bool
}

extension Connection {
    /// Whether ``acceptsJSON(under:)`` marked this request as an API request.
    var roost_forcesJSONErrors: Bool { self[ErrorFormatKey.self] ?? false }
}

/// Marks the requests under `prefixes` as API requests, as Phoenix's
/// `plug :accepts, ["json"]` does for an `:api` pipeline: their errors are
/// JSON whatever `Accept` says, including `curl`'s `*/*`, and so is the 404 of
/// a path no route covers.
///
/// Install it in ``RoostApp/plugs``, which run before the router, so it also
/// covers a path no route matches:
///
/// ```swift
/// var plugs: [Plug] {
///     [requestId(), roost_requestLogger(), acceptsJSON(under: ["/api"])]
///         + browserPlugs(except: ["/api"])
/// }
/// ```
///
/// A prefix covers itself and the paths under it: `"/api"` covers `/api` and
/// `/api/v1/monitors`, not `/apis`. With no prefix, every request is covered,
/// as in a scope's pipeline.
public func acceptsJSON(under prefixes: [String] = []) -> Plug {
    let prefixes = prefixes.map(roost_normalizedPrefix)
    return { conn in
        guard prefixes.isEmpty || roost_path(conn, isUnder: prefixes) else { return conn }
        return conn.assign(ErrorFormatKey.self, value: true)
    }
}

/// `"/api/"` and `"/api"` both cover `/api` and the paths under it.
func roost_normalizedPrefix(_ prefix: String) -> String {
    prefix.count > 1 && prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
}

/// Whether the request's path, without its query, is one of `prefixes` or under one.
func roost_path(_ conn: Connection, isUnder prefixes: [String]) -> Bool {
    let path = conn.request.path.map { String($0.prefix { $0 != "?" }) } ?? "/"
    return prefixes.contains { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") }
}

// MARK: - Client errors

/// An HTTP error whose message is written for the client.
///
/// Outside development, Roost answers a `NexusHTTPError` with its status alone,
/// because a message may describe the server. A `ClientError`'s message is
/// shown in every environment, in the JSON body and on the error page:
///
/// ```swift
/// guard let monitor = try await context.find(id) else {
///     throw ClientError(.notFound, "No monitor here")
/// }
/// ```
///
/// The JSON body is `{"error": "Not Found", "status": "404", "message": "No monitor here"}`.
public struct ClientError: HTTPErrorConvertible, Equatable {
    public let status: HTTPResponse.Status
    public let message: String

    public init(_ status: HTTPResponse.Status, _ message: String) {
        self.status = status
        self.message = message
    }

    public var httpError: NexusHTTPError { NexusHTTPError(status, message: message) }
}

// MARK: - JSON for APIs

extension JSONEncoder {
    /// An encoder for API responses: keys in snake_case, split before digits
    /// as well (`uptime24h` is `uptime_24h`), dates in ISO 8601, and sorted keys
    /// so a response reads the same each time.
    ///
    /// ```swift
    /// return try conn.json(value: MonitorJSON(monitor), encoder: .api)
    /// ```
    ///
    /// A synthesized `Encodable` leaves out an optional that is `nil`. Wrap the
    /// property in ``Nullable`` to write `null` instead.
    public static var api: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .custom { path in
            APICodingKey(stringValue: roost_snakeCase(path.last!.stringValue))
        }
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

extension JSONDecoder {
    /// A decoder for the requests of an API that answers with ``Foundation/JSONEncoder/api``:
    /// snake_case keys, split before digits, and dates in ISO 8601.
    public static var api: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            APICodingKey(stringValue: roost_camelCase(path.last!.stringValue))
        }
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private struct APICodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// `openIncidentID` → `open_incident_id`, `uptime24h` → `uptime_24h`,
/// `oauth2Token` → `oauth2_token`. An array index or a key that is already
/// snake_case stays as it is.
func roost_snakeCase(_ key: String) -> String {
    let characters = Array(key)
    var result = ""
    for (index, character) in characters.enumerated() {
        if index > 0 {
            let previous = characters[index - 1]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            let startsWord = character.isUppercase
                && (previous.isLowercase || previous.isNumber || (previous.isUppercase && next?.isLowercase == true))
            // A digit after a lowercase word starts one, unless a letter follows
            // that makes it part of a name such as `oauth2Token`.
            let startsNumber = character.isNumber && previous.isLetter
                && !(next.map { $0.isUppercase } ?? false)
            if startsWord || startsNumber { result.append("_") }
        }
        result.append(contentsOf: character.lowercased())
    }
    return result
}

/// `open_incident_id` → `openIncidentId`, `uptime_24h` → `uptime24h`.
/// Decoding compares this with the property's name, so an acronym such as
/// `ID` needs a `CodingKeys` entry.
func roost_camelCase(_ key: String) -> String {
    let parts = key.split(separator: "_", omittingEmptySubsequences: true)
    guard let first = parts.first else { return key }
    return String(first) + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
}

/// An optional that an API writes as `null` when it has no value, instead of
/// leaving its key out as a synthesized `Encodable` does.
///
/// ```swift
/// struct MonitorJSON: Codable {
///     var name: String
///     @Nullable var openIncidentID: UUID?
/// }
/// // {"name": "API", "open_incident_id": null}
/// ```
@propertyWrapper
public struct Nullable<Wrapped> {
    public var wrappedValue: Wrapped?

    public init(wrappedValue: Wrapped?) {
        self.wrappedValue = wrappedValue
    }
}

extension Nullable: Sendable where Wrapped: Sendable {}
extension Nullable: Equatable where Wrapped: Equatable {}
extension Nullable: Hashable where Wrapped: Hashable {}

extension Nullable: Encodable where Wrapped: Encodable {
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let wrappedValue { try container.encode(wrappedValue) } else { try container.encodeNil() }
    }
}

extension Nullable: Decodable where Wrapped: Decodable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        wrappedValue = container.decodeNil() ? nil : try container.decode(Wrapped.self)
    }
}

extension KeyedDecodingContainer {
    /// A missing key decodes as `nil`, as it does for a plain optional.
    public func decode<Wrapped: Decodable>(_ type: Nullable<Wrapped>.Type, forKey key: Key) throws -> Nullable<Wrapped> {
        try decodeIfPresent(type, forKey: key) ?? Nullable(wrappedValue: nil)
    }
}
