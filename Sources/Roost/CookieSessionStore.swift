import Crypto
import Foundation
import Logging
import Synchronization

/// Keeps the session in its cookie, encrypted and authenticated, like Phoenix's
/// cookie store: sessions survive a restart without a store on the server.
///
/// ```swift
/// let sessionStore: (any SessionStore)? = CookieSessionStore()
/// ```
///
/// The cookie holds the session's values, sealed with AES-256-GCM under a key
/// derived from `ROOST_SECRET_KEY_BASE`. The browser can neither read nor
/// change them, and a cookie no longer opens once the session's time to live
/// has passed. Servers that share the variable read each other's sessions.
///
/// Where the key comes from:
/// - `ROOST_SECRET_KEY_BASE`, in every environment, when it's set. It needs at
///   least 32 bytes; `openssl rand -base64 48` prints a suitable one.
/// - In production, nothing else: the app stops at launch without it.
/// - In development, a key generated once and kept in
///   `.build/roost-session-key` under the app's working directory, so sessions
///   survive the restarts of `roost server`.
/// - In tests, a key that lasts as long as the test process.
///
/// A browser keeps about 4 KB in a cookie. Session values must be strings,
/// numbers, booleans, or arrays and dictionaries of those, as with
/// ``KeyValueSessionStore``. A session that doesn't fit, or that holds another
/// type, fails the request when it's saved, with an error that says why.
///
/// Signing out can't reach a cookie the browser already has: a copy of it
/// keeps its values until it expires. Sign users out by revoking a token kept
/// on the server, as the apps `roost gen auth` writes do, whose sessions hold
/// a token that the database must still know. Code that trusts the user ID in
/// the session alone, as ``fetchSessionUser(_:)`` does, keeps a copied cookie
/// signed in until it expires.
public struct CookieSessionStore: SessionStore {
    /// The key's bytes: swift-crypto's `SymmetricKey` isn't `Sendable` on Linux.
    let key: Result<Data, CookieSessionError>

    /// A store with the key `ROOST_SECRET_KEY_BASE` gives, or, without it, the
    /// key of the environment: an error in production, a key kept in
    /// `.build/roost-session-key` in development, one for the process in tests.
    public init() {
        self.init(
            environment: ProcessInfo.processInfo.environment, env: Roost.env,
            developmentKeyFile: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(".build/roost-session-key"))
    }

    /// A store whose key derives from `secretKeyBase`, which needs at least 32 bytes.
    public init(secretKeyBase: String) {
        key = Self.key(fromBase: secretKeyBase, named: "The secret key base")
    }

    init(environment: [String: String], env: Environment, developmentKeyFile: URL) {
        if let base = environment["ROOST_SECRET_KEY_BASE"], !base.isEmpty {
            key = Self.key(fromBase: base, named: "ROOST_SECRET_KEY_BASE")
            return
        }
        switch env {
        case .prod:
            key = .failure(CookieSessionError(.misconfigured, """
                CookieSessionStore needs ROOST_SECRET_KEY_BASE in production. Set it to at least 32 random \
                bytes, such as the output of `openssl rand -base64 48`, and give every server the same value.
                """))
        case .test:
            key = .success(Self.testKey)
        case .dev:
            key = .success(Self.developmentKey(at: developmentKeyFile))
        }
    }

    // MARK: - SessionStore

    /// The values in a session cookie, or `nil` for a cookie that was changed, has
    /// expired, or was sealed with another key. The session plug opens the cookie itself.
    public func get(_ id: String) async throws -> [String: any Sendable]? {
        try open(id)?.data
    }

    /// Does nothing: the session plug writes the session into the response's cookie.
    public func set(_ id: String, data: [String: any Sendable], ttl: Duration?) async throws {}

    /// Does nothing: the session plug removes the cookie.
    public func delete(_ id: String) async throws {}

    // MARK: - Sealing

    /// The most a browser keeps for one cookie, its name and value together.
    static let cookieLimit = 4096

    /// Ties a sealed value to its use, and names its format.
    private static let associatedData = Data("roost-session-1".utf8)
    private static let prefix = "1."

    /// What a session cookie holds, under short keys, since every byte counts.
    private struct Payload: Codable {
        /// The session's ID, which stays the same until the session is renewed.
        var i: String
        /// When the session expires, in seconds since 1970. `nil` doesn't expire.
        var e: Int?
        /// The session's values.
        var v: [String: SessionValue]
    }

    /// The cookie value that holds the session's `data`, its `id` and its expiry.
    ///
    /// - Throws: ``CookieSessionError/Kind/misconfigured`` without a key,
    ///   ``CookieSessionError/Kind/tooLarge`` for a session that doesn't fit in
    ///   a cookie named `cookieName`, and ``KeyValueStoreError/Kind/unencodable``
    ///   for a value a session can't hold.
    func seal(
        _ data: [String: any Sendable], id: String, ttl: Duration?, cookieName: String, now: Date = Date()
    ) throws -> String {
        let key = SymmetricKey(data: try key.get())
        var values: [String: SessionValue] = [:]
        for (name, value) in data {
            guard let value = try SessionValue(value, key: name) else { continue }
            values[name] = value
        }
        let expires = ttl.map { ttl in
            let seconds = Double(ttl.components.seconds) + Double(ttl.components.attoseconds) / 1e18
            return Int((now.timeIntervalSince1970 + seconds).rounded(.down))
        }
        let payload = try JSONEncoder().encode(Payload(i: id, e: expires, v: values))
        // A 12-byte nonce, the default, always has a combined form.
        let combined = try AES.GCM.seal(payload, using: key, authenticating: Self.associatedData).combined!
        let cookie = Self.prefix + Auth.base64URLEncode(Array(combined))
        let size = cookieName.utf8.count + 1 + cookie.utf8.count
        guard size <= Self.cookieLimit else {
            throw CookieSessionError(.tooLarge, """
                The session takes \(size) bytes in its cookie, more than the \(Self.cookieLimit) a browser keeps. \
                Keep large values in the database and their ID in the session.
                """)
        }
        return cookie
    }

    /// The session in a cookie value, or `nil` for one that was changed, has
    /// expired, or was sealed with another key.
    ///
    /// - Throws: ``CookieSessionError/Kind/misconfigured`` without a key.
    func open(_ cookie: String, now: Date = Date()) throws -> (id: String, data: [String: any Sendable])? {
        let key = SymmetricKey(data: try key.get())
        guard cookie.hasPrefix(Self.prefix),
              let combined = Auth.base64URLDecode(String(cookie.dropFirst(Self.prefix.count))),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let payload = try? AES.GCM.open(box, using: key, authenticating: Self.associatedData),
              let session = try? JSONDecoder().decode(Payload.self, from: payload)
        else { return nil }
        if let expires = session.e, Double(expires) <= now.timeIntervalSince1970 { return nil }
        return (session.i, session.v.mapValues(\.value))
    }

    // MARK: - Keys

    /// The session key derived from `base`, so the same base can key other uses apart from sessions.
    static func key(fromBase base: String, named name: String) -> Result<Data, CookieSessionError> {
        guard base.utf8.count >= 32 else {
            return .failure(CookieSessionError(.misconfigured, """
                \(name) has \(base.utf8.count) bytes; CookieSessionStore needs at least 32. \
                `openssl rand -base64 48` prints a suitable value.
                """))
        }
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(base.utf8)), salt: Data("roost session cookie".utf8),
            info: Data(), outputByteCount: 32)
        return .success(key.withUnsafeBytes { Data($0) })
    }

    /// The key of every store in a test process, so all of a test's apps open each other's cookies.
    private static let testKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }

    /// Development keys by file, read or created once for the process.
    private static let developmentKeys = Mutex<[String: Data]>([:])

    /// The key kept in `file`, which is created the first time with a random key
    /// that only its owner can read.
    static func developmentKey(at file: URL) -> Data {
        developmentKeys.withLock { keys in
            if let key = keys[file.path] { return key }
            let key = readOrCreateKey(at: file)
            keys[file.path] = key
            return key
        }
    }

    private static func readOrCreateKey(at file: URL) -> Data {
        let logger = Logger(label: "roost.session")
        if let key = readKey(at: file) { return key }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let bytes = Array(key)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // O_EXCL: of two servers starting together, both keep the key the first one wrote.
        let descriptor = Foundation.open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if descriptor >= 0 {
            let written = bytes.withUnsafeBytes { Foundation.write(descriptor, $0.baseAddress, $0.count) }
            close(descriptor)
            if written == bytes.count {
                logger.notice(
                    "Generated the development session key in \(file.path). In production, set ROOST_SECRET_KEY_BASE.")
                return key
            }
            try? FileManager.default.removeItem(at: file)
        } else if errno == EEXIST, let existing = readKey(at: file) {
            return existing
        }
        logger.warning("""
            Could not keep the development session key in \(file.path), so sessions end when the app restarts. \
            Set ROOST_SECRET_KEY_BASE, or delete the file if it is damaged.
            """)
        return key
    }

    private static func readKey(at file: URL) -> Data? {
        guard let data = try? Data(contentsOf: file), data.count == 32 else { return nil }
        return data
    }
}

/// Why a cookie session can't be read or written.
public struct CookieSessionError: Error, Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Hashable {
        /// There is no key: `ROOST_SECRET_KEY_BASE` is missing in production, or too short.
        case misconfigured
        /// The session doesn't fit in a cookie.
        case tooLarge
    }

    public let kind: Kind
    public let description: String

    init(_ kind: Kind, _ description: String) {
        self.kind = kind
        self.description = description
    }
}

/// The cookie value that `flushSession()` sealed, for the response hook to write.
///
/// A reference, because the hook runs on the connection the pipeline returns,
/// which `flushSession()` can't change.
final class SealedSession: Sendable {
    private let value = Mutex<String?>(nil)

    var cookie: String? { value.withLock { $0 } }

    func set(_ cookie: String) { value.withLock { $0 = cookie } }
}
