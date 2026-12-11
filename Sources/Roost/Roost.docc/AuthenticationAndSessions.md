# Authentication and sessions

Load a trusted identity, scope domain operations to it, and persist session changes.

## Overview

Use the generated authentication workflow when building a conventional browser
app. The lower-level APIs let you supply your own user model, token lookup, and
session store; they do not replace credential validation in your application.

### Configure one session store

```swift
let sessionStore: (any SessionStore)? = CookieSessionStore()

var plugs: [Plug] {
    [requestId(), roost_requestLogger()] + browserPlugs()
}
```

These properties belong on your ``RoostApp``. The store is created once for the
application. Bootstrap installs its session middleware before application
middleware, and `RoostTest.TestApp` follows the same rule.

To customize cookie name or TTL, install `session(store:cookieName:ttl:)`
directly in `plugs` instead of configuring `sessionStore`. Choose one method;
each store works the same either way. The defaults are `_roost_session` and 24
hours.

The session cookie is `HttpOnly` and `SameSite=Lax`. Over HTTPS it is also
`Secure`, so a browser never sends it over plain HTTP. A request is HTTPS when
the app serves TLS itself with `ServerConfig(tls:)`, or when the proxy that
ended TLS sends `X-Forwarded-Proto: https`. Over plain HTTP the cookie isn't
`Secure`, so an app on `http://localhost` keeps its session. See "End TLS" in
<doc:ConfigurationAndDeployment>.

``CookieSessionStore`` keeps each session in its cookie, encrypted and
authenticated with AES-256-GCM, like Phoenix's cookie store. Sessions survive
restarts, and every server reads them without a shared store. The key derives
from `ROOST_SECRET_KEY_BASE`, at least 32 bytes, which production requires; in
development Roost generates one in `.build/roost-session-key`, and tests use
one for the process. A cookie holds about 4 KB and the value types listed
below: a session that doesn't fit fails its request with an error that says
so. Signing out can't reach a cookie the browser already has, so a copy keeps
its values until the session's time to live passes. End sessions by revoking a
token kept on the server, as the apps `roost gen auth` writes do, rather than
by trusting the user ID in the session alone.

``KeyValueSessionStore`` keeps sessions in the app's key-value store. That
store is in memory until you set `ROOST_STORE_URL`; with Valkey, sessions
survive restarts and are shared between replicas. See <doc:KeyValueStores>.
Session values must then be strings, numbers, booleans, or arrays and
dictionaries of those.

``MemorySessionStore`` is process-local and accepts any value. Sessions
disappear on restart and are not shared between replicas. Implement
``SessionStore`` when you need another persistence model.

### Generate browser authentication

After the CLI setup in <doc:GettingStarted>, run this from an app root:

```sh
roost gen auth
```

The generator adds user and token models, migrations, credential handling,
`RegistrationController`, `SessionController`, `ConfirmationController`,
`ResetPasswordController`, and `SettingsController` with their routes in
`Routes/AuthRoutes.swift`, templates, current-user loading, and tests of the
emailed flows. After migrations, registration and login are at
`/auth/register` and `/auth/login`, and the signed-in user's settings at
`/auth/settings`.

Password hashing uses the framework's ``Auth`` helpers. Successful login stores
a random session token, persists its digest for later lookup, and rotates the
session ID. Logout removes authentication from the session and deletes the
corresponding token record through the generated context.

`/auth/reset` asks for an email address and sends a link through the app's
mailer; see <doc:SendingEmail>. The request answers the same way whether or
not the address has an account. The link holds a random token that works once
and expires after an hour, and only its digest is stored. Choosing a new
password deletes every token of the user, so their open sessions end, and
leaves them to log in. Set the sender's address in
`Notifiers/UserNotifier.swift`, and `ROOST_URL` in production so the link
names the app's public address.

Registration signs the new user in and emails a confirmation link, which works
once for seven days. The link opens a page whose button confirms the account,
so a mail scanner that follows links confirms nothing, and `/auth/confirm/new`
sends another link to an account that still needs one. An unconfirmed account
works: `user.confirmedAt` is `nil` until the user confirms, so a plug that
requires it can redirect elsewhere.

`/auth/settings` changes the email or the password, each after the current
password. A new email takes effect when the user opens the link sent to it,
which stops working if the email changes first. A new password deletes every
token of the user, so every other session ends, and signs the request that
changed it in again.

### Distinguish loading from requiring a user

A fetch-user plug validates a token and sets the current user before a protected
route runs. `requireAuth()` then redirects a missing identity to the login page.
It does not load a user or validate a password by itself.

`requireAuth()` saves the path of a GET request it refuses, and
`conn.redirectAfterLogin()` goes back to it once the reader has signed in.
Someone who opened the login page by themselves goes to
``RoostApp/signedInPath``, `/` by default:

```swift
// In the app:
var signedInPath: String { "/bookmarks" }

// In the login and registration actions:
return conn.loginUser(user, token: token).redirectAfterLogin()
```

`optionalAuth()` is a pass-through marker; it also does not perform token lookup.
For bearer authentication, use a preceding bearer-token loader before
`requireApiAuth()`. That requirement plug checks the resulting identity and
returns 401 when absent.

``Authenticatable`` gives a user a stable `authID`. The low-level
`conn.loginUser` helper establishes session identity but does not write your
application's token table. If you use it directly, persist the token digest
and implement revocation yourself.

### Scope each domain operation

Use `conn.authenticatedUserID` after authentication middleware has established
an identity. `conn.authUserID` is only the raw session hint; it is not a
replacement for validated identity.

An ``AuthScope`` gives that identity a type. Its ``AuthScope/scopeId`` has the
type of the owner's primary key, so a `UUID` key needs no string conversion:

```swift
struct ReaderScope: AuthScope {
    let userID: UUID
    var scopeId: UUID? { userID }
}
```

Set the scope in the plug that loads the user, and require it where a request
needs one. ``Nexus/Connection/requireScope(_:)`` throws a 401 when no scope is
set:

```swift
// In the fetch-user plug:
return conn.setCurrentUser(user).setScope(ReaderScope(userID: user.id))

// In a controller:
let reader = try conn.requireScope(ReaderScope.self)
let context = BookmarksContext(repo: conn.repo(), reader: reader)
```

The context then limits every query and write to the reader's records with a
``ScopedRepo``; see <doc:DataAndMigrations>.

The resource generator accepts `--scope user_id`. Its handlers obtain the
owner from authentication, and its contexts check that owner on reads,
updates, and deletes. A submitted `user_id` cannot choose someone else's scope.

Read the authentication state with ``Nexus/Connection/currentUser(_:)``,
``Nexus/Connection/authenticatedUserID``, ``Nexus/Connection/authContext``, and
``Nexus/Connection/currentScope(_:)``. Roost stores it under typed assign keys.

Browser cookies also authenticate JSON requests in this workflow. Mutating
requests must supply the current CSRF token, including an `X-CSRF-Token` header
when submitting JSON. See <doc:ViewsAndForms> for token-aware forms.

### Understand session persistence

Session helpers return an updated connection. Keep and return that value:

```swift
return conn
    .putSessionValue("onboardingStep", 2)
    .putFlash(.info, "Saved")
    .redirect(to: "/next")
```

Later middleware sees mutations immediately. Roost awaits persistence when the
pipeline finishes, before synchronous response hooks and cookie emission.
Redirects and halted responses use the same finalization path.

Nexus string helpers (`getSession`, `putSession`, `deleteSession`) and Roost's
typed helpers share the same session state. Authentication, CSRF, and flash
therefore operate on one store.

If you embed `session(store:)` in a standalone Nexus pipeline, await
`conn.flushSession()` before `runBeforeSend()`. Roost applications and their test
harness already do this; no sleeps or manual flush are needed in request tests.
