# Spec: Mail that leaves the server

**Status:** Approved
**Date:** 2026-12-09
**Depends on:** nothing. Spec 26 builds roost-cli's password reset on it.

---

## 1. Goal

An app can send a mail in production, see it in development, and assert on it
in a test. Today none of the three holds.

## 2. What exists

All in `Sources/Roost/Mailer.swift`:

- `SMTPDelivery` is a deprecated stub that logs a warning.
- The only entry point is the global `Mailer.delivery`, a
  `nonisolated(unsafe) static var`. No request carries a mailer, `RoostApp`
  has no hook, and `TestApp` doesn't touch mail. Tests swap the global by
  hand, which races when Swift Testing runs them in parallel.
- `LoggerDelivery` logs the recipient, sender and subject, but not the body,
  so a developer can't follow a link in a mail.
- `Email` doesn't reject CR or LF in its header fields. A client that writes
  them as they are is open to header injection.
- Nothing knows the app's public URL. Only `ROOST_HOST` and `ROOST_PORT`
  exist, and a link built from the request's `Host` header can be poisoned by
  whoever sends the request.

## 3. Decisions

- SMTP in the core, on swift-nio. Every provider offers an SMTP relay, and
  swift-nio and swift-nio-ssl are already in the graph, so nothing new is
  fetched. No trait: a trait exists to avoid fetching a package.
- `SMTPDelivery` keeps its name and loses its deprecation. An app that filled
  in a host and a password wanted the mail to go.
- In production without `ROOST_SMTP_URL`, the logger delivery warns on the
  first send, as the store warns for its memory fallback. The app still starts.
- No `JobContext.mailer` and no `Email: Codable`. Add them when a job sends
  mail.

## 4. API

```swift
public struct SMTPDelivery: MailDelivery {
    public enum Security: Sendable { case implicitTLS, startTLS, none }

    /// smtps://user:password@host:465 uses implicit TLS;
    /// smtp://user:password@host:587 requires STARTTLS.
    public init(url: String) throws
    public init(host: String, port: Int = 587, username: String, password: String,
                security: Security = .startTLS)
    // init(host:port:username:password:useTLS:) stays.
}

public protocol RoostApp {
    /// Default: SMTPDelivery from ROOST_SMTP_URL when it is set, otherwise LoggerDelivery.
    var mailer: any MailDelivery { get }
}

public enum MailerKey: AssignKey { public typealias Value = any MailDelivery }
extension Connection { public var mailer: any MailDelivery { get } }

extension TestApp {
    /// The mails this app sent. Each TestApp has its own.
    public var mailbox: TestDelivery { get }
}

extension Roost {
    /// An absolute URL from ROOST_URL. In development it falls back to
    /// http://ROOST_HOST:ROOST_PORT; in production a missing ROOST_URL throws.
    public static func url(_ path: String) throws -> String
}
```

- The client authenticates with AUTH PLAIN or LOGIN, whichever the server
  offers. `Security.none` sends the password in the clear and is for a local
  relay such as Mailpit.
- One connection per message. No pool.
- `deliver` throws `MailError.invalidHeader` when the recipient, the sender or
  the subject contains CR or LF.
- `roost_applicationPipeline` assigns `MailerKey`, so the server and `TestApp`
  share the path. `main()` also sets `Mailer.delivery` to `app.mailer`, so code
  that calls the global keeps working. Access to the global becomes safe.
- `LoggerDelivery` logs the body.

## 5. Files

- `Sources/Roost/Mailer.swift`; new internal `Sources/Roost/SMTPClient.swift`.
- `Sources/Roost/RoostApp.swift`, `RequestPipeline.swift`, `Environment.swift`.
- `Sources/RoostTest/TestApp.swift`.
- `Package.swift`: declare swift-nio, which `ServerConfig.swift` already
  imports.
- `AGENTS.md`: `SMTPDelivery` leaves the list of stubs.

## 6. Tests

- Against a fake SMTP server in the test process, on `127.0.0.1` port 0: EHLO,
  STARTTLS with a self-signed certificate, AUTH PLAIN and LOGIN, dot-stuffing,
  a subject outside ASCII, a 5xx answer that throws, and CR or LF rejected.
- Two `TestApp`s keep separate mailboxes.
- `Roost.url` with and without `ROOST_URL`, in development and in production.

## 7. Documentation

- New `Sources/Roost/Roost.docc/SendingEmail.md`, in the Topics of `Roost.md`.
- `ConfigurationAndDeployment.md`: `ROOST_SMTP_URL` and `ROOST_URL`.
- `ProjectStatus.md` and `TestingYourApp.md`.
- `CHANGELOG.md`, under Unreleased, with an **Upgrade** note: `SMTPDelivery`
  now sends mail, and an app sets `ROOST_SMTP_URL` and `ROOST_URL`. An app with
  its own `mailer` property on its `RoostApp` type must check that it still
  compiles.

## 8. Risks

- STARTTLS adds the TLS handler after the server's 220 answer, then sends EHLO
  again. Get the order from the tests, not from memory.
- An app that still configures the stub starts sending real mail.

## 9. Done when

`swift build` prints no warnings, `swift test` passes, and
`python3 scripts/build_docs.py` passes.
