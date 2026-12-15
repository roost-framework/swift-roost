# Sending email

Send mail in production, read it in development, and assert on it in tests.

## Overview

A request sends mail through ``Nexus/Connection/mailer``:

```swift
POST("/password/reset") { conn in
    let form = try conn.permit(ResetRequest.self)
    let token = try await Accounts.resetToken(for: form.email, repo: conn.repo())
    try await conn.mailer.deliver(Email(
        to: form.email,
        from: "Reading Room <noreply@example.com>",
        subject: "Reset your password",
        body: "Open this link to choose a new password: \(try Roost.url("/password/reset?token=\(token)"))"
    ))
    return conn.redirect(to: "/login")
}
```

The token travels in the query string, under a name the request log hides:
``roost_requestLogger(filterParameters:logger:)`` writes a request's path as it
is, and shows a parameter whose name contains `token` as `[FILTERED]`.
``tracing(tracer:)`` hides it in a span's URL the same way. `roost gen auth` writes a complete password reset this way, with its notifier
in `Notifiers/UserNotifier.swift`; see <doc:AuthenticationAndSessions>.

A job sends through ``JobContext/mailer``, which is the same mailer. Other
code without a connection calls ``Mailer/deliver(_:)``: `main()` points
``Mailer/delivery`` at the same mailer.

### Choose where mail goes

``RoostApp/mailer`` decides. Its default reads `ROOST_SMTP_URL`:

| `ROOST_SMTP_URL` | Mailer |
| --- | --- |
| `smtps://user:password@smtp.example.com:465` | ``SMTPDelivery`` with implicit TLS. The port defaults to 465. |
| `smtp://user:password@smtp.example.com:587` | ``SMTPDelivery`` that requires STARTTLS. The port defaults to 587. |
| `smtp://localhost:1025?tls=none` | ``SMTPDelivery`` without encryption, for a relay on the same machine such as Mailpit. The port defaults to 25. |
| Unset | Outside production, ``LoggerDelivery``, which logs each email, body included, so you can follow its links. In production, a logger that leaves the body out, because a body can hold a credential such as a password reset link, and warns on the first email that none leaves the server. |

Percent-encode reserved characters in the username and password. A value that
can't be read stops the app at startup. The error says what an SMTP URL needs
and doesn't print the URL, so the password stays out of the logs.

Every email provider offers an SMTP relay. ``SMTPDelivery`` opens one
connection per email, authenticates with AUTH PLAIN or AUTH LOGIN, whichever
the server offers, and skips authentication when the username is empty. With
``SMTPDelivery/Security/startTLS``, it refuses to send if the server doesn't
offer STARTTLS.

A local relay such as Mailpit has no TLS: ask for none by name, with
`ROOST_SMTP_URL=smtp://localhost:1025?tls=none`. The app keeps the default
mailer, so production still reads its own `ROOST_SMTP_URL`. Without TLS a
password crosses the network in the clear: keep `tls=none` to a relay on the
same machine.

To keep that choice in the app's code, versioned with it like Phoenix's
`config/dev.exs`, return ``Mailer/environmentDelivery(_:env:)`` from your own
`mailer` outside development, with ``SMTPDelivery/Security/none`` for the
relay:

```swift
var mailer: any MailDelivery {
    Roost.env == .dev
        ? SMTPDelivery(host: "localhost", port: 1025, username: "", password: "", security: .none)
        : Mailer.environmentDelivery()
}
```

Production then still reads `ROOST_SMTP_URL`, warns when no mail leaves the
server, and stops at launch on an unreadable URL.

### Build links

A link in an email leaves the request, so it needs the app's public address.
``Roost/Roost/url(_:)`` reads it from `ROOST_URL`, never from the request's
`Host` header, which whoever sends the request chooses:

```sh
ROOST_URL=https://reading.example.com
```

Outside production, an unset `ROOST_URL` falls back to
`http://ROOST_HOST:ROOST_PORT`. In production, it throws.

### Attach files

Pass ``EmailAttachment`` values to an ``Email``; ``SMTPDelivery`` sends them
after the body, as a multipart message:

```swift
let invoice = EmailAttachment(filename: "invoice.pdf", contentType: "application/pdf", data: pdf)
try await conn.mailer.deliver(Email(
    to: customer.email, from: "billing@example.com", subject: "Your invoice",
    body: "Your invoice is attached.", attachments: [invoice]))
```

A filename may use any script. The development logger names each attachment
with its type and size, and `TestApp`'s mailbox keeps them on the emails it
collects. An attachment whose filename holds a control character, or whose
content type isn't a media type such as `application/pdf`, fails with
``MailError/invalidHeader(_:)`` before anything is sent.

### Add headers

``Email/headers`` carries other headers, such as `Reply-To`, or the
`List-Unsubscribe` pair that Gmail and Yahoo ask of bulk mail (RFC 8058):

```swift
try await conn.mailer.deliver(Email(
    to: subscriber.email, from: "status@example.com", subject: "Incident resolved", body: text,
    headers: ["List-Unsubscribe": "<\(unsubscribeURL)>",
              "List-Unsubscribe-Post": "List-Unsubscribe=One-Click"]))
```

``SMTPDelivery`` writes them after its own, in the order of their names, and
encodes a value outside ASCII. A header it writes itself, such as `Subject` or
`Content-Type`, a name that isn't printable ASCII or holds a colon, and a value
with a CR or LF fail with ``MailError/invalidHeader(_:)``, which names the header.

### Keep headers safe

``SMTPDelivery`` throws ``MailError/invalidHeader(_:)`` before it connects
when the recipient, the sender, or the subject contains a CR or LF, so a
value from a form can't add a `Bcc:` header. It also throws when an address,
the part inside `<…>` if there is one, is empty or contains `<`, `>`,
whitespace or a control character, which could add a parameter to the SMTP
command that carries it, or isn't ASCII, which the client can't send. A subject outside ASCII is
encoded for you, and so is a display name, as in `Équipe <team@example.com>`.

### Test mail

`TestApp` gives each test app its own `mailbox`, a ``TestDelivery``, whatever
``RoostApp/mailer`` says, so tests never send mail and don't see each other's:

```swift
@Test func resetSendsALink() async throws {
    let app = try await TestApp(ReadingRoom.self)
    _ = try await app.post("/password/reset", form: ["email": "ada@example.com"])
    let sent = await app.mailbox.sentEmails
    #expect(sent.map(\.to) == ["ada@example.com"])
    #expect(sent.first?.body.contains("/password/reset/") == true)
    await app.shutdown()
}
```

The mailbox collects what goes through `conn.mailer` and through a job's
``JobContext/mailer``. Mail sent with ``Mailer/deliver(_:)`` from a test goes
to ``Mailer/delivery`` instead.

## Topics

- ``Email``
- ``EmailAttachment``
- ``MailDelivery``
- ``SMTPDelivery``
- ``LoggerDelivery``
- ``TestDelivery``
- ``Mailer``
- ``MailerKey``
- ``MailError``
