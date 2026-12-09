import Testing

@testable import Roost

@Suite("Roost.url")
struct RoostURLTests {
    @Test func usesROOST_URLInEveryEnvironment() throws {
        for env in [Environment.dev, .test, .prod] {
            #expect(try Roost.url("/reset/abc", environment: ["ROOST_URL": "https://example.com/"], env: env)
                == "https://example.com/reset/abc")
        }
        #expect(try Roost.url("confirm", environment: ["ROOST_URL": "https://example.com"], env: .prod)
            == "https://example.com/confirm")
    }

    @Test func fallsBackToHostAndPortInDevelopment() throws {
        #expect(try Roost.url("/a", environment: [:], env: .dev) == "http://127.0.0.1:8080/a")
        #expect(try Roost.url("/a", environment: ["ROOST_HOST": "localhost", "ROOST_PORT": "4000"], env: .dev)
            == "http://localhost:4000/a")
    }

    @Test func throwsInProductionWithoutROOST_URL() {
        #expect(throws: ServerConfigError.self) { try Roost.url("/a", environment: [:], env: .prod) }
    }
}
