import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacrosGenericTestSupport
import Testing

@testable import RoostMacros

private let macros = [
    "Controller": MacroSpec(type: ControllerMacro.self, conformances: ["Controller"]),
    "Resource": MacroSpec(type: ResourceMacro.self, conformances: ["ResourceController"]),
]

private func expect(_ source: String, expands expanded: String, diagnostics: [DiagnosticSpec], sourceLocation: SourceLocation = #_sourceLocation) {
    assertMacroExpansion(source, expandedSource: expanded, diagnostics: diagnostics, macroSpecs: macros) { failure in
        Issue.record(Comment(rawValue: failure.message), sourceLocation: sourceLocation)
    }
}

@Suite("Controller macros")
struct ControllerMacroTests {
    @Test("@Resource asks for a name that ends in Controller, and adds nothing else")
    func resourceName() {
        expect("@Resource struct Bookmarks {}", expands: "struct Bookmarks {}", diagnostics: [
            DiagnosticSpec(
                message: "@Resource names a resource after its controller, such as BookmarkController for Bookmark; rename Bookmarks to end in Controller.",
                line: 1, column: 1),
        ])
    }

    @Test("A controller is a struct")
    func notStruct() {
        expect("@Controller final class PageController {}", expands: "final class PageController {}", diagnostics: [
            DiagnosticSpec(message: "A controller is a struct: Roost makes one for each request.", line: 1, column: 1),
        ])
    }

    @Test("@Controller needs an action")
    func noActions() {
        let source = """
            @Controller struct PageController {
                func title(_ page: String) -> Connection { conn }
                private func home() -> Connection { conn }
            }
            """
        expect(source, expands: String(source.dropFirst("@Controller ".count)), diagnostics: [
            DiagnosticSpec(
                message: "@Controller found no actions. An action is an instance method that takes no parameters and returns Connection.",
                line: 1, column: 1),
        ])
    }

    @Test("Names are pluralized as roost-cli names generated views", arguments: [
        ("Bookmark", "Bookmarks"), ("Category", "Categories"), ("Box", "Boxes"),
        ("Person", "People"), ("Day", "Days"), ("ReadingList", "ReadingLists"),
    ])
    func plurals(singular: String, plural: String) {
        #expect(pluralize(singular) == plural)
    }
}
