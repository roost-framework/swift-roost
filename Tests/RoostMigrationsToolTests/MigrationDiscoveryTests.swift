import Testing
@testable import RoostMigrationsTool

@Suite("Migration discovery")
struct MigrationDiscoveryTests {
    private func migration(_ file: String, _ source: String) -> Result<MigrationDiscovery.Migration, MigrationDiscovery.Problem> {
        MigrationDiscovery.migration(at: "/app/Sources/App/Migrations/\(file)", source: source)
    }

    @Test("A file named after its ID registers the type its name spells")
    func registersTheTypeItsNameSpells() {
        let source = """
            import Roost

            struct AddWebhookUrlToMonitors: Migration {
                static let id = "1796991164_add_webhook_url_to_monitors"
                var change: MigrationPlan { AlterTable("monitors") { $0.add("webhook_url", .text) } }
            }
            """
        #expect(migration("1796991164_add_webhook_url_to_monitors.swift", source)
            == .success(.init(id: "1796991164_add_webhook_url_to_monitors", type: "AddWebhookUrlToMonitors")))
    }

    @Test("The type's capitalization is free, so acronyms need no inflection rules")
    func acronymsKeepTheirCapitalization() {
        let source = """
            final class AddWebhookURLToMonitors: Migration {
                static let id = "1796991164_add_webhook_url_to_monitors"
            }
            """
        #expect(migration("1796991164_add_webhook_url_to_monitors.swift", source)
            == .success(.init(id: "1796991164_add_webhook_url_to_monitors", type: "AddWebhookURLToMonitors")))
    }

    @Test("A file that isn't named after an ID is refused, with the name its ID gives")
    func refusesAFileNotNamedAfterItsID() throws {
        let source = """
            struct IndexReadingQueues: Migration {
                static let id = "1791704721_index_reading_queues"
            }
            """
        guard case .failure(let problem) = migration("IndexReadingQueues.swift", source) else {
            Issue.record("expected a problem")
            return
        }
        #expect(problem.line == 1)
        #expect(problem.message.contains("Rename it to 1791704721_index_reading_queues.swift"))
        #expect(problem.description.hasPrefix("/app/Sources/App/Migrations/IndexReadingQueues.swift:1: error: "))
    }

    @Test("A file must declare the type its name spells")
    func refusesAFileWithoutItsType() throws {
        let source = """
            struct CreateUsers: Migration {
                static let id = "1791140833_create_posts"
            }
            """
        guard case .failure(let problem) = migration("1791140833_create_posts.swift", source) else {
            Issue.record("expected a problem")
            return
        }
        #expect(problem.message.contains("a type named CreatePosts"))
    }

    @Test("The ID must be the file's name, so a copied file can't keep its original's ID")
    func refusesAnIDThatDiffersFromTheFileName() throws {
        let source = """
            import Roost

            struct CreatePosts: Migration {
                static let id = "1791140833_create_users"
            }
            """
        guard case .failure(let problem) = migration("1791140834_create_posts.swift", source) else {
            Issue.record("expected a problem")
            return
        }
        #expect(problem.line == 4)
        #expect(problem.message.hasPrefix("CreatePosts.id must be \"1791140834_create_posts\""))
    }

    @Test("The registry lists the bundled SQL first, then each migration")
    func writesTheRegistry() {
        let registry = MigrationDiscovery.registry(
            [.init(id: "1_create_users", type: "CreateUsers"), .init(id: "2_add_url", type: "AddURL")],
            sqlDirectory: "SQL"
        )
        #expect(registry.contains([
            "    static var discovered: MigrationRegistry {",
            "        MigrationRegistry {",
            "            SQLMigrations(bundle: .module, directory: \"SQL\")",
            "            CreateUsers()",
            "            AddURL()",
            "        }",
            "    }",
        ].joined(separator: "\n")))
        #expect(!MigrationDiscovery.registry([], sqlDirectory: nil).contains("SQLMigrations"))
    }

    @Test("Suggested type names capitalize each word of the file name")
    func suggestsTypeNames() {
        #expect(MigrationDiscovery.typeName(spelling: "add_v2_index_to_posts") == "AddV2IndexToPosts")
    }
}
