import Foundation
import Roost
import RoostTest
import Testing

private struct UploadApp: RoostApp {
    var sessionStore: SessionStore? { MemorySessionStore() }
    var plugs: [Plug] { browserPlugs(maxBodySize: 1024, maxBodySizes: ["/photos": 32 * 1024]) }
    var maxRequestBodySize: Int { 64 * 1024 }

    @RouteBuilder var routes: [Route] {
        GET("/token") { conn in conn.text(conn.csrfToken) }
        POST("/notes") { conn in conn.text(conn.upload("file")?.filename ?? "none") }
        POST("/photosets") { conn in conn.text(conn.upload("photo")?.filename ?? "none") }
        POST("/photos/upload") { conn in
            guard let photo = conn.upload("photo") else { return conn.text("none") }
            return try conn.json(value: [
                "filename": photo.filename, "type": photo.contentType, "size": String(photo.data.count),
                "caption": conn.bodyParams["caption"] ?? "",
            ])
        }
        PUT("/photos/upload") { conn in conn.text("replaced with \(conn.upload("photo")?.filename ?? "nothing")") }
    }
}

@Suite("Uploads")
struct UploadTests {
    private func signedIn() async throws -> (TestBrowser<UploadApp>, String) {
        let browser = try await TestApp(UploadApp.self).browser()
        return (browser, try await browser.get("/token").text)
    }

    @Test func aFormSendsAFileWithItsFields() async throws {
        let (browser, token) = try await signedIn()
        let photo = Upload(filename: "sunset.jpg", contentType: "image/jpeg", data: Data(repeating: 7, count: 2_000))
        let response = try await browser.post(
            "/photos/upload", form: ["_csrf_token": token, "caption": "Sunset"], files: ["photo": photo])
        #expect(response.status == .ok)
        #expect(response.json as? [String: String]
            == ["filename": "sunset.jpg", "type": "image/jpeg", "size": "2000", "caption": "Sunset"])
    }

    @Test func aFileInputLeftEmptyIsNoUpload() async throws {
        let (browser, token) = try await signedIn()
        let response = try await browser.post(
            "/photos/upload", form: ["_csrf_token": token], files: ["photo": Upload(filename: "", data: Data())])
        #expect(response.text == "none")
    }

    @Test(arguments: [
        ("C:\\Users\\ada\\photo.png", "photo.png"), ("../../etc/passwd", "passwd"), ("tab\tname.txt", "tabname.txt"),
    ])
    func theFilenameLosesItsFolders(sent: String, kept: String) async throws {
        let (browser, token) = try await signedIn()
        let response = try await browser.post(
            "/photos/upload", form: ["_csrf_token": token], files: ["photo": Upload(filename: sent, data: Data("x".utf8))])
        #expect(response.json["filename"] as? String == kept)
        #expect(response.json["type"] as? String == "application/octet-stream")
    }

    @Test func aPathPrefixHasItsOwnLimit() async throws {
        let (browser, token) = try await signedIn()
        let file = ["file": Upload(filename: "big.txt", data: Data(repeating: 65, count: 2_000))]
        #expect(try await browser.post("/notes", form: ["_csrf_token": token], files: file).status == .contentTooLarge)
        let photo = ["photo": Upload(filename: "big.jpg", data: Data(repeating: 65, count: 2_000))]
        #expect(try await browser.post("/photos/upload", form: ["_csrf_token": token], files: photo).status == .ok)
        #expect(try await browser.post("/photos/upload?x=1", form: ["_csrf_token": token], files: photo).status == .ok)
        // The prefix covers whole path segments.
        #expect(try await browser.post("/photosets", form: ["_csrf_token": token], files: photo).status == .contentTooLarge)
    }

    @Test func theAppLimitComesFirst() async throws {
        let (browser, token) = try await signedIn()
        let photo = ["photo": Upload(filename: "huge.jpg", data: Data(repeating: 65, count: 100_000))]
        #expect(try await browser.post("/photos/upload", form: ["_csrf_token": token], files: photo).status == .contentTooLarge)
    }

    @Test func anEditFormWithAFileOverridesItsMethod() async throws {
        let (browser, token) = try await signedIn()
        let photo = ["photo": Upload(filename: "dawn.jpg", data: Data("x".utf8))]
        let response = try await browser.post("/photos/upload", form: ["_csrf_token": token, "_method": "put"], files: photo)
        #expect(response.text == "replaced with dawn.jpg")
    }

    @Test func anUploadNeedsTheCSRFToken() async throws {
        let (browser, _) = try await signedIn()
        let photo = ["photo": Upload(filename: "sunset.jpg", data: Data("x".utf8))]
        #expect(try await browser.post("/photos/upload", form: [:], files: photo).status == .forbidden)
    }
}
