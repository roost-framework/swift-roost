import Foundation
import HTTPTypes
import protocol Roost.SessionStore
import NexusRouter
import RoostTest
import Testing

@testable import Roost

private let base = String(repeating: "k", count: 48)

/// Stores and reads typed session values, in a session kept in its cookie.
private struct CookieApp: RoostApp {
    var sessionStore: SessionStore? { CookieSessionStore(secretKeyBase: base) }

    @RouteBuilder var routes: [Route] {
        POST("/put") { conn in
            conn.putSessionValue("theme", "dark")
                .putSessionValue("count", 3)
                .putSessionValue("ratio", 2.0)
                .putSessionValue("admin", true)
                .putSessionValue("tags", ["a", "b"])
                .putSessionValue("prefs", ["lang": "fr"])
                .text("stored")
        }
        GET("/read") { conn in
            let tags = conn.sessionValue("tags") as? [any Sendable] ?? []
            let prefs = conn.sessionValue("prefs") as? [String: any Sendable] ?? [:]
            return try conn.json(value: [
                "theme": conn.sessionValue("theme") as? String ?? "",
                "count": "\(conn.sessionValue("count") as? Int ?? 0)",
                "ratio": "\(conn.sessionValue("ratio") as? Double ?? 0)",
                "admin": "\(conn.sessionValue("admin") as? Bool ?? false)",
                "tags": tags.compactMap { $0 as? String }.joined(separator: ","),
                "lang": prefs["lang"] as? String ?? "",
            ])
        }
        GET("/untouched") { conn in conn.text("nothing stored") }
        POST("/renew") { conn in conn.renewSessionID().text("renewed") }
        DELETE("/session") { conn in conn.clearSessionID().text("cleared") }
        POST("/large") { conn in conn.putSessionValue("blob", String(repeating: "x", count: 5_000)).text("stored") }
        POST("/uuid") { conn in conn.putSessionValue("id", UUID()).text("stored") }
    }
}

/// The same app behind TLS. `TestApp` never opens the certificate files.
private struct TLSCookieApp: RoostApp {
    var server: ServerConfig { ServerConfig(tls: .init(certificatePath: "/unused/cert.pem", keyPath: "/unused/key.pem")) }
    var sessionStore: SessionStore? { CookieSessionStore(secretKeyBase: base) }
    var routes: [Route] { CookieApp().routes }
}

/// A file in a new temporary directory, for a development key.
private func keyFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("roost-cookie-\(UUID().uuidString)/.build/roost-session-key")
}

@Suite("Cookie sessions")
struct CookieSessionTests {
    @Test("A session's values come back from its cookie, typed, and the cookie doesn't show them")
    func roundTrip() async throws {
        let browser = try await TestApp(CookieApp.self).browser()
        let stored = try await browser.post("/put", form: [:])
        let cookie = try #require(stored.cookies[defaultSessionCookie])
        #expect(cookie.hasPrefix("1."))
        // Encrypted: the sealed bytes don't hold the values or their keys.
        let sealed = Data(try #require(Auth.base64URLDecode(String(cookie.dropFirst(2)))))
        for plain in ["theme", "dark", "prefs"] {
            #expect(sealed.range(of: Data(plain.utf8)) == nil, "\(plain)")
        }
        let read = try await browser.get("/read")
        #expect(read.json["theme"] as? String == "dark")
        #expect(read.json["count"] as? String == "3")
        #expect(read.json["ratio"] as? String == "2.0")
        #expect(read.json["admin"] as? String == "true")
        #expect(read.json["tags"] as? String == "a,b")
        #expect(read.json["lang"] as? String == "fr")
    }

    @Test("A session survives a restart: another app with the same key opens its cookie")
    func survivesRestart() async throws {
        let stored = try await TestApp(CookieApp.self).post("/put", form: [:])
        let cookie = try #require(stored.cookies[defaultSessionCookie])
        let restarted = try await TestApp(CookieApp.self)
        let read = try await restarted.get("/read", headers: ["Cookie": "\(defaultSessionCookie)=\(cookie)"])
        #expect(read.json["theme"] as? String == "dark")
    }

    @Test("A changed cookie, one sealed with another key, or a server session's ID starts a new session")
    func rejectsCookiesItDidNotSeal() async throws {
        let app = try await TestApp(CookieApp.self)
        let cookie = try #require(try await app.post("/put", form: [:]).cookies[defaultSessionCookie])
        var changed = Array(cookie)
        changed[changed.count / 2] = changed[changed.count / 2] == "A" ? "B" : "A"
        let foreign = try CookieSessionStore(secretKeyBase: String(repeating: "z", count: 48))
            .seal(["theme": "dark"], id: "x", ttl: nil, cookieName: defaultSessionCookie)
        for value in [String(changed), foreign, "1.garbage", UUID().uuidString, ""] {
            let read = try await app.get("/read", headers: ["Cookie": "\(defaultSessionCookie)=\(value)"])
            #expect(read.json["theme"] as? String == "", "\(value)")
        }
    }

    @Test("A cookie no longer opens once the session's time to live has passed")
    func expires() throws {
        let store = CookieSessionStore(secretKeyBase: base)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cookie = try store.seal(["theme": "dark"], id: "s", ttl: .seconds(60), cookieName: "c", now: now)
        #expect(try store.open(cookie, now: now.addingTimeInterval(59))?.data["theme"] as? String == "dark")
        #expect(try store.open(cookie, now: now.addingTimeInterval(60)) == nil)
        let lasting = try store.seal(["theme": "dark"], id: "s", ttl: nil, cookieName: "c", now: now)
        #expect(try store.open(lasting, now: now.addingTimeInterval(1e9))?.id == "s")
    }

    @Test("A request that doesn't touch the session writes no cookie")
    func noCookieWithoutChanges() async throws {
        let app = try await TestApp(CookieApp.self)
        #expect(try await app.get("/untouched").header("Set-Cookie") == nil)
        let browser = app.browser()
        _ = try await browser.post("/put", form: [:])
        #expect(try await browser.get("/read").header("Set-Cookie") == nil)
    }

    @Test("Renewing keeps the values under a new ID, and clearing removes the cookie")
    func renewAndClear() async throws {
        let browser = try await TestApp(CookieApp.self).browser()
        let first = try #require(try await browser.post("/put", form: [:]).cookies[defaultSessionCookie])
        let second = try #require(try await browser.post("/renew", form: [:]).cookies[defaultSessionCookie])
        let store = CookieSessionStore(secretKeyBase: base)
        let before = try #require(try store.open(first)), after = try #require(try store.open(second))
        #expect(before.id != after.id)
        #expect(after.data["theme"] as? String == "dark")
        #expect(try await browser.get("/read").json["theme"] as? String == "dark")

        let cleared = try #require(try await browser.request(method: .delete, path: "/session").header("Set-Cookie"))
        #expect(cleared.contains("Max-Age=0"), "\(cleared)")
        #expect(try await browser.get("/read").json["theme"] as? String == "")
    }

    @Test("A session too large for a cookie, or holding a value a cookie can't, fails without a cookie")
    func refusesWhatACookieCannotHold() async throws {
        let app = try await TestApp(CookieApp.self)
        for path in ["/large", "/uuid"] {
            let response = try await app.post(path, form: [:])
            #expect(response.status == .internalServerError, "\(path)")
            #expect(response.header("Set-Cookie") == nil, "\(path)")
        }
        let error = try #require(throws: CookieSessionError.self) {
            try CookieSessionStore(secretKeyBase: base)
                .seal(["blob": String(repeating: "x", count: 5_000)], id: "s", ttl: nil, cookieName: "c")
        }
        #expect(error.kind == .tooLarge)
        #expect(error.description.contains("4096"))
    }

    @Test("The cookie is Secure when the app serves TLS itself")
    func secureOverTLS() async throws {
        let app = try await TestApp(TLSCookieApp.self)
        let cookie = try #require(try await app.post("/put", form: [:]).header("Set-Cookie"))
        #expect(cookie.contains("; HttpOnly; SameSite=Lax") && cookie.hasSuffix("; Secure"), "\(cookie)")
    }

    @Test("ROOST_SECRET_KEY_BASE keys the store in every environment, and production needs it")
    func environmentKey() throws {
        let fromEnvironment = CookieSessionStore(
            environment: ["ROOST_SECRET_KEY_BASE": base], env: .prod, developmentKeyFile: keyFile())
        let cookie = try fromEnvironment.seal(["theme": "dark"], id: "s", ttl: nil, cookieName: "c")
        #expect(try CookieSessionStore(secretKeyBase: base).open(cookie)?.data["theme"] as? String == "dark")

        guard case .failure(let missing) = CookieSessionStore(environment: [:], env: .prod, developmentKeyFile: keyFile()).key
        else { Issue.record("production started without a key"); return }
        #expect(missing.kind == .misconfigured)
        #expect(missing.description.contains("ROOST_SECRET_KEY_BASE"))

        guard case .failure(let short) = CookieSessionStore(
            environment: ["ROOST_SECRET_KEY_BASE": "too short"], env: .dev, developmentKeyFile: keyFile()).key
        else { Issue.record("a short base was accepted"); return }
        #expect(short.description.contains("at least 32"))
        #expect(throws: CookieSessionError.self) {
            try CookieSessionStore(secretKeyBase: "short").seal([:], id: "s", ttl: nil, cookieName: "c")
        }
    }

    @Test("In development the key is created once, readable by its owner only, and kept for later runs")
    func developmentKey() throws {
        let file = keyFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent()) }
        let store = CookieSessionStore(environment: [:], env: .dev, developmentKeyFile: file)
        let cookie = try store.seal(["theme": "dark"], id: "s", ttl: nil, cookieName: "c")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try Data(contentsOf: file).count == 32)

        // A later run reads the file: another path holding the same bytes gives the same key.
        let copy = keyFile()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent().deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: file).write(to: copy)
        let later = CookieSessionStore(environment: [:], env: .dev, developmentKeyFile: copy)
        #expect(try later.open(cookie)?.data["theme"] as? String == "dark")

        // Tests share a key for the process.
        let test = try CookieSessionStore(environment: [:], env: .test, developmentKeyFile: keyFile())
            .seal(["theme": "dark"], id: "s", ttl: nil, cookieName: "c")
        #expect(try CookieSessionStore(environment: [:], env: .test, developmentKeyFile: keyFile()).open(test) != nil)
        #expect(try store.open(test) == nil)
    }
}
