import SwiftDiagnostics
import SwiftParser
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

/// The expanded source and the diagnostics, as `error: …` or `warning: …`.
private func expand(_ source: String) -> (source: String, diagnostics: [String]) {
    let file = Parser.parse(source: source)
    let context = BasicMacroExpansionContext(sourceFiles: [file: .init(moduleName: "App", fullFilePath: "App.swift")])
    let expanded = file.expand(macroSpecs: macros, contextGenerator: { _ in context })
    let diagnostics = context.diagnostics.map { "\($0.diagMessage.severity == .error ? "error" : "warning"): \($0.message)" }
    return (expanded.description, diagnostics)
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

    @Test("@Resource writes a path for each page the controller's actions serve")
    func paths() {
        let all = expand("@Resource struct NoteController {}").source
        for page in ["case index", "case new", "case show(Context.ID)", "case edit(Context.ID)"] {
            #expect(all.contains(page + "\n"))
        }
        #expect(all.contains("static var resourcePath: String {\n        \"/notes\"\n    }"))

        // A record's page stays while update or delete serves it; the list's while create does.
        let writes = expand("@Resource(except: [.index, .new, .show, .edit]) struct NoteController {}").source
        #expect(writes.contains("case index\n") && writes.contains("case show(Context.ID)\n"))
        #expect(!writes.contains("case new\n") && !writes.contains("case edit(Context.ID)\n"))
        let reads = expand("@Resource(except: [.index, .create, .update, .delete, .edit]) struct NoteController {}").source
        #expect(!reads.contains("case index\n") && reads.contains("case show(Context.ID)\n"))

        // The struct's own declarations take their place.
        let declared = expand("""
            @Resource struct NoteController {
                static let resourcePath = "/admin/notes"
                static func path(_ note: Note) -> String { "" }
            }
            """).source
        #expect(!declared.contains("var resourcePath") && !declared.contains("enum Path"))
    }

    @Test("@Resource(except:) writes no convention and no case for the actions it names")
    func exceptActions() {
        let (source, diagnostics) = expand("@Resource(except: [.index, .new]) struct NoteController {}")
        #expect(diagnostics.isEmpty)
        for action in ["index", "new"] {
            #expect(!source.contains("case `\(action)`"))
            #expect(!source.contains("func `\(action)`"))
        }
        for action in ["create", "show", "edit", "update", "delete"] {
            #expect(source.contains("case `\(action)`\n"))
            #expect(source.contains("func `\(action)`"))
        }

        // An action the struct declares is kept.
        let declared = expand("@Resource(except: [.index]) struct NoteController { func index() -> Connection { conn } }")
        #expect(declared.diagnostics.isEmpty)
        #expect(declared.source.contains("case `index`"))

        let variable = expand("@Resource(except: hidden) struct NoteController {}")
        #expect(variable.diagnostics == [
            "error: @Resource reads the actions of except: from the source; write them as an array literal, such as [.index]."
        ])
        #expect(!variable.source.contains("enum Action"))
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

    @Test("A public controller's members are public, so it conforms to Controller")
    func publicController() {
        let result = expand("""
            @Resource public struct BookmarkController {
                public func read() -> Connection { conn }
            }
            """)
        #expect(result.diagnostics == [])
        for member in ["public typealias Context", "public enum Action", "public let conn", "public nonisolated static func action",
                       "public nonisolated static var flash", "extension BookmarkController: nonisolated ResourceController"] {
            #expect(result.source.contains(member), "\(member)")
        }
    }

    @Test("A controller holds no stored properties and no initializer of its own")
    func storedState() {
        let result = expand("""
            @Controller struct PageController {
                let repo: Repo
                var visits = 0
                static let shared = 1
                var title: String { "Home" }
                init(repo: Repo) { self.repo = repo }
                func home() -> Connection { conn }
            }
            """)
        #expect(result.diagnostics == [
            "error: A controller holds no stored properties: Roost makes one for each request, with only conn. Make repo computed, or read it from conn.",
            "error: Roost makes the controller for each request with init(_ conn:); remove this initializer.",
        ])
    }

    @Test("An action can't be mutating")
    func mutatingAction() {
        let result = expand("""
            @Controller struct PageController {
                mutating func home() -> Connection { conn }
            }
            """)
        #expect(result.diagnostics == [
            "error: An action can't be mutating: Roost makes a new controller for each request.",
        ])
    }

    @Test("A method named after a REST action that doesn't replace it is an error, or a warning when it takes parameters")
    func ignoredReplacement() {
        let result = expand("""
            @Resource struct BookmarkController {
                private func show() -> Connection { conn }
                func index(page: Int) -> Connection { conn }
                func show(_ note: String) -> String { note }
                func edit() -> String { "" }
                func delete() async throws -> Connection { conn }
            }
            """)
        let clash = "action @Resource writes; to replace it, make it an instance method that isn't private and returns Connection."
        #expect(result.diagnostics == [
            "error: show clashes with the show \(clash)",
            "warning: index doesn't replace @Resource's index: a replacement is an instance method that isn't private, takes no parameters, and returns Connection.",
            "error: edit clashes with the edit \(clash)",
        ])
    }

    @Test("A qualified Connection return type still makes an action")
    func qualifiedConnection() {
        let result = expand("""
            @Controller struct PageController {
                func home() -> Nexus.Connection { conn }
            }
            """)
        #expect(result.diagnostics == [])
        #expect(result.source.contains("case `home`"))
    }

    @Test("An action inside #if, or declared twice, is an error")
    func unseenActions() {
        let result = expand("""
            @Controller struct PageController {
                func home() -> Connection { conn }
                func home() async -> Connection { conn }
                #if DEBUG
                func debug() -> Connection { conn }
                #elseif os(Linux)
                private func helper() -> Connection { conn }
                #endif
            }
            """)
        #expect(result.diagnostics == [
            "error: The macro can't see debug inside #if, so it wouldn't be an action; move it out of #if.",
            "error: home is declared more than once; an action is a single method.",
        ])
    }

    @Test("@Resource writes each convention as a method, so a method elsewhere with its name fails to compile")
    func conventionsAreMethods() {
        let source = expand("@Resource struct BookmarkController { func show() -> Connection { conn } }").source
        #expect(source.contains("func `index`() async throws -> Connection"))
        #expect(source.contains("func `new`() throws -> Connection"))
        #expect(!source.contains("func `show`()"))
        #expect(source.contains("case .`show`:\n            Self(conn).`show`()"))
    }

    @Test("Titles and flash messages name a multi-word resource in words")
    func humanNames() {
        let source = expand("@Resource struct ReadingListController {}").source
        for text in ["typealias Context = ReadingListsContext", "ReadingListsIndexView(readingLists: $0)",
                     #"title: "Reading lists""#, #"title: "New Reading list""#, #"title: "Edit Reading list""#,
                     #"created: "Reading list created""#, "ReadingListEditView.init(readingList:values:errors:)"] {
            #expect(source.contains(text), "\(text)")
        }
    }

    @Test("Names read as words", arguments: [
        ("Bookmark", "Bookmark"), ("ReadingList", "Reading list"), ("HTTPLog", "HTTP log"), ("UserAPIKey", "User API key"),
    ])
    func words(name: String, words: String) {
        #expect(humanize(name) == words)
    }

    // roost-cli's FieldParserTests checks its copy of `pluralize` against this same list.
    @Test("Names are pluralized as roost-cli names generated views", arguments: [
        // Regular
        ("Bookmark", "Bookmarks"), ("Box", "Boxes"), ("Match", "Matches"), ("Dish", "Dishes"),
        ("Class", "Classes"), ("Day", "Days"),
        // Irregular
        ("Person", "People"), ("Child", "Children"), ("Status", "Statuses"), ("Index", "Indices"),
        // Words in us, is, y and f
        ("Bus", "Buses"), ("Campus", "Campuses"), ("Virus", "Viruses"), ("Analysis", "Analyses"),
        ("Category", "Categories"), ("Leaf", "Leaves"), ("Knife", "Knives"),
        // Already plural
        ("Bookmarks", "Bookmarks"), ("Buses", "Buses"), ("Categories", "Categories"),
        ("People", "People"), ("Children", "Children"),
        // Several words
        ("BlogPost", "BlogPosts"), ("ReadingList", "ReadingLists"), ("UserCategory", "UserCategories"),
    ])
    func plurals(singular: String, plural: String) {
        #expect(pluralize(singular) == plural)
    }
}
