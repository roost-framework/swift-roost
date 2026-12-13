import Nexus
import NexusRouter
import NIOSSL
@testable import RoostTest
import Spectro
import Testing
@testable import Roost

@Suite("Database")
struct DatabaseTests {
    @Test func explicitPoolBudgetIsIndependentOfCoreCount() {
        let db = Database.postgres(pool: .init(maxConnections: 3, acquireTimeout: .milliseconds(200)), environment: [:])
        let configuration = db.spectroConfiguration()
        #expect(configuration.maxConnectionsPerEventLoop * configuration.numberOfThreads == 3)
        #expect(configuration.connectionAcquireTimeout == .milliseconds(200))
        #expect(db.spectroConfiguration(database: "scratch").connectionAcquireTimeout == .milliseconds(200))
        #expect(Database.postgres(environment: [:]).pool == nil)
        #expect(roost_httpError(for: SpectroError.connectionPoolExhausted)?.status == .serviceUnavailable)
    }

    @Test func postgresWithExplicitValues() {
        let db = Database(
            hostname: "db.example.com",
            port: 5433,
            username: "admin",
            password: "secret",
            database: "myapp"
        )
        #expect(db.hostname == "db.example.com")
        #expect(db.port == 5433)
        #expect(db.username == "admin")
        #expect(db.password == "secret")
        #expect(db.database == "myapp")
    }

    @Test func postgresFactoryAppendsSuffix() {
        // In dev environment (default), database name gets _dev suffix
        let db = Database.postgres(database: "donut_shop")
        // Since tests run with Roost.env == .dev by default
        #expect(db.database == "donut_shop_dev")
    }

    @Test func postgresFactoryDefaultHostname() {
        let db = Database.postgres(database: "myapp")
        #expect(db.hostname == "localhost")
        #expect(db.port == 5432)
        #expect(db.username == "postgres")
        #expect(db.password == "postgres")
    }

    @Test func databaseURLSuppliesEveryPart() {
        let db = Database.postgres(
            database: "app",
            environment: [
                "DATABASE_URL":
                    "postgres://app_user:p%40ss@db.example.com:6543/app_prod?sslmode=require&channel_binding=require",
                "DB_HOST": "ignored.example.com",
                "DB_NAME": "ignored",
            ])
        #expect(db.hostname == "db.example.com")
        #expect(db.port == 6543)
        #expect(db.username == "app_user")
        #expect(db.password == "p@ss")
        #expect(db.database == "app_prod")
        #expect(db.tls == .require)
    }

    @Test func testsUseOnlyTheirOwnDatabaseOverrides() {
        Roost.$environmentOverride.withValue(.test) {
            var env = ["DATABASE_URL": "postgres://remote/dev", "DB_NAME": "production"]
            let db = Database.postgres(database: "app", environment: env)
            #expect(db.database == "app_test")
            #expect(db.hostname == "localhost")
            env["ROOST_TEST_DB_NAME"] = "scratch"
            #expect(Database.postgres(database: "app", environment: env).database == "scratch")
            env["ROOST_TEST_DATABASE_URL"] = "postgres://testhost/dedicated"
            let dedicated = Database.postgres(database: "app", environment: env)
            #expect(dedicated.database == "dedicated")
            #expect(dedicated.hostname == "testhost")
        }
    }

    @Test func otherVariablesSupplyWhatTheURLLeavesOut() {
        let db = Database.postgres(
            database: "app",
            environment: ["DATABASE_URL": "postgresql://db.example.com", "DB_USER": "someone", "DB_NAME": "named"])
        #expect(db.hostname == "db.example.com")
        #expect(db.port == 5432)
        #expect(db.username == "someone")
        #expect(db.password == "postgres")
        #expect(db.database == "named")
        #expect(db.tls == .disable)
    }

    @Test func argumentsTakePrecedenceOverTheURL() {
        let db = Database.postgres(
            hostname: "h", port: 1, username: "u", password: "p", database: "app", tls: .verifyFull,
            environment: ["DATABASE_URL": "postgres://a:b@c:2/d?sslmode=disable"])
        #expect(db.hostname == "h")
        #expect(db.port == 1)
        #expect(db.username == "u")
        #expect(db.password == "p")
        #expect(db.tls == .verifyFull)
        // `database` is a base name, which a name in the URL replaces.
        #expect(db.database == "d")
    }

    @Test func withoutAURLTheOtherVariablesApply() {
        let db = Database.postgres(database: "app", environment: ["DB_HOST": "db.internal", "DB_PORT": "5433"])
        #expect(db.hostname == "db.internal")
        #expect(db.port == 5433)
        #expect(db.database == "app_dev")
        #expect(db.tls == .disable)
    }

    @Test(arguments: [
        "mysql://db.example.com/app",
        "postgres:///app",
        "not a url",
        "postgres://db.example.com/app?sslmode=prefer",
        "postgres://db.example.com/app?sslmode=allow",
    ])
    func rejectsAURLItCannotUse(url: String) {
        #expect(DatabaseURL(url) == nil)
    }

    @Test func tlsModesChooseTheCertificateChecks() {
        func checks(_ tls: Database.TLS) -> CertificateVerification? {
            Database(hostname: "h", port: 5432, username: "u", password: "p", database: "d", tls: tls)
                .tlsConfiguration?.certificateVerification
        }
        #expect(checks(.disable) == nil)
        #expect(checks(.require) == CertificateVerification.none)
        #expect(checks(.verifyCA) == .noHostnameVerification)
        #expect(checks(.verifyFull) == .fullVerification)
        let plain = Database(hostname: "h", port: 5432, username: "u", password: "p", database: "d")
        #expect(plain.tls == .disable)
        #expect(plain.spectroConfiguration().tlsConfiguration == nil)
        #expect(plain.spectroConfiguration(database: "other").database == "other")
    }

    @Test func refusedUnencryptedConnectionSaysWhatToChange() {
        struct ServerMessage: Error, CustomStringConvertible, Sendable { var description: String }
        let refused = SpectroError.connectionFailed(underlying: ServerMessage(
            description: #"pg_hba.conf rejects connection for host "10.0.0.5", user "app", database "app", no encryption"#))
        #expect(roost_encryptionHint(for: refused)?.contains("sslmode=require") == true)
        let password = SpectroError.connectionFailed(underlying: ServerMessage(
            description: #"password authentication failed for user "app""#))
        #expect(roost_encryptionHint(for: password) == nil)
    }

    @Test func isSendable() {
        let db: any Sendable = Database.postgres(database: "test")
        #expect(db is Database)
    }
}

private struct NoDatabaseApp: RoostApp {
    var routes: [Route] { [] }
}

/// Names its database by a base, which each environment suffixes.
private struct NamedDatabaseApp: RoostApp {
    var database: Database? { Database.postgres(hostname: "127.0.0.1", port: 1, database: "named") }
    var routes: [Route] { [] }
}

@Suite("Test database")
struct TestDatabaseTests {
    @Test func appWithoutADatabaseIsRefused() async {
        await #expect(throws: MissingTestDatabase.self) {
            try await withTestDatabase(NoDatabaseApp.self) { _ in }
        }
    }

    @Test func configurationIsReadAsInTheTestEnvironment() {
        #expect(Database.postgres(database: "named").database == "named_dev")
        #expect(testDatabase(of: NamedDatabaseApp.self)?.database == "named_test")
    }

    @Test(.enabled(if: PostgresTestDatabase.database != nil))
    func pendingMigrationsAreAppliedFirst() async throws {
        try await withTestDatabase(MigratingApp.self) { repo in
            try await repo.executeRawSQL("insert into test_migrated_widgets values (1)")
            let rows = try await repo.executeRawQuery(sql: "select count(*) from test_migrated_widgets")
            #expect(try rows.map { try $0.decode(Int.self) } == [1])
        }
        // Once per process: the second call finds nothing pending, and the insert rolled back.
        try await withTestDatabase(MigratingApp.self) { repo in
            let rows = try await repo.executeRawQuery(sql: "select count(*) from test_migrated_widgets")
            #expect(try rows.map { try $0.decode(Int.self) } == [0])
        }
    }

    @Test func migrationsThatCantBeAppliedNameTheCommandThatSetsUpTheDatabase() async throws {
        let error = await #expect(throws: TestMigrationFailed.self) {
            try await withTestDatabase(UnreachableMigratingApp.self) { _ in }
        }
        #expect(error?.database == "unreachable_test")
        #expect(error?.description.contains("Couldn't apply the pending migrations to the test database unreachable_test: ") == true)
        #expect(error?.description.hasSuffix("`ROOST_ENV=test roost db setup` creates the database and migrates it.") == true)
    }

    @Test(.enabled(if: PostgresTestDatabase.database != nil))
    func bodyRunsInATransactionThatRollsBack() async throws {
        try await withTestDatabase(PostgresApp.self) { repo in
            try await repo.executeRawSQL("create table test_database_helper (id int primary key)")
            try await repo.executeRawSQL("insert into test_database_helper values (1)")
            // A statement that fails leaves the test's transaction usable.
            await #expect(throws: (any Error).self) {
                try await repo.executeRawSQL("insert into test_database_helper values (1)")
            }
            try await repo.executeRawSQL("insert into test_database_helper values (2)")
            // A transaction the code under test starts is a savepoint of the test's.
            try await repo.transaction { transaction in
                try await transaction.executeRawSQL("insert into test_database_helper values (3)")
            }
            let rows = try await repo.executeRawQuery(sql: "select id from test_database_helper order by id")
            #expect(try rows.map { try $0.decode(Int.self) } == [1, 2, 3])
        }
        // The table was rolled back with the rest, so the same test can run again.
        try await withTestDatabase(PostgresApp.self) { repo in
            try await repo.executeRawSQL("create table test_database_helper (id int)")
        }
    }
}

/// Connects to the server the PostgreSQL tests use.
private struct PostgresApp: RoostApp {
    var database: Database? { PostgresTestDatabase.database }
    var routes: [Route] { [] }
}

/// A migration the test database hasn't seen.
private struct CreateTestMigratedWidgets: Migration {
    static let id = "1797000000_create_test_migrated_widgets"
    var change: MigrationPlan {
        SQL(up: "create table test_migrated_widgets (id int primary key)", down: "drop table test_migrated_widgets")
    }
}

/// Declares a migration registry, as apps that roost generates do.
private struct MigratingApp: RoostApp {
    var database: Database? { PostgresTestDatabase.database }
    var migrations: MigrationRegistry? { MigrationRegistry { CreateTestMigratedWidgets() } }
    var routes: [Route] { [] }
}

/// Declares migrations for a database no server answers.
private struct UnreachableMigratingApp: RoostApp {
    var database: Database? { Database.postgres(hostname: "127.0.0.1", port: 1, database: "unreachable") }
    var migrations: MigrationRegistry? { MigrationRegistry { CreateTestMigratedWidgets() } }
    var routes: [Route] { [] }
}
