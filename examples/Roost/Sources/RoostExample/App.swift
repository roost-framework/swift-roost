import Roost

@main
struct RoostExample: RoostApp {
    let database: Database? = Database.postgres(database: "roost")

    /// The SQL history in `Migrations/SQL/`, then the Swift migrations written since,
    /// as the RoostMigrations plugin finds them in `Migrations/`.
    /// `RoostExample migrate plan` prints the SQL without a database.
    var migrations: MigrationRegistry? { .discovered }

    let sessionStore: (any SessionStore)? = KeyValueSessionStore()

    var layout: HTMLLayout? {
        { conn, title, content in LayoutView(conn: conn, title: title, content: content).render() }
    }

    var plugs: [Plug] {
        [requestId(), roost_requestLogger(), roost_staticFiles()] + browserPlugs() + [
            fetchCurrentUser(),
            // roost:plugs
        ]
    }

    @RouteBuilder var routes: [Route] {
        scope("/auth") { authRoutes() }
        scope("/", through: [requireAuth()]) {
            live("/bookmarks", BookmarksLive(), title: "Your reading queue")
        }
        // The reading queue is the live page; `delete` still redirects to it.
        resources("/bookmarks", BookmarkController.self)
        POST("/bookmarks/:id/read", BookmarkController.self, .read)
        scope("/api") { resources("/bookmarks", BookmarkAPIController.self) }
        // roost:routes
        GET("/", PageController.self, .home)
    }

    func willStart(spectro: SpectroClient) async throws {
        if Self.demoMode { try await seedDemo(repo: spectro.repository()) }
    }

    static var demoMode: Bool {
        Roost.env == .dev && ProcessInfo.processInfo.environment["ROOST_DEMO"] == "1"
    }
}
