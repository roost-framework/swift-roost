import SwiftCompilerPlugin
import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

@main
struct RoostMacrosPlugin: CompilerPlugin {
    let providingMacros: [any Macro.Type] = [ControllerMacro.self, ResourceMacro.self]
}

/// `@Controller`: a struct's instance methods that take nothing and return a
/// `Connection` become its actions.
public struct ControllerMacro: MemberMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        try requireStruct(declaration, node)
        let actions = actionMethods(in: declaration)
        guard !actions.isEmpty else {
            throw DiagnosticsError(diagnostics: [Diagnostic(node: node, message: ControllerDiagnostic.noActions)])
        }
        return members(actions)
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        actionMethods(in: declaration).isEmpty ? [] : try conformance(of: type, to: "Controller", declaration, protocols)
    }
}

/// `@Resource`: a controller named `<Name>Controller` whose seven REST actions
/// follow Roost's conventions unless the struct declares them.
public struct ResourceMacro: MemberMacro, ExtensionMacro {
    static let restActions = ["index", "new", "create", "show", "edit", "update", "delete"]

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let typeName = try requireStruct(declaration, node).name.text
        guard let name = resourceName(typeName) else {
            throw DiagnosticsError(diagnostics: [Diagnostic(node: node, message: ControllerDiagnostic.resourceName(typeName))])
        }
        let plural = pluralize(name)
        let one = lowerFirst(name)
        let many = lowerFirst(plural)

        let declared = actionMethods(in: declaration)
        let conventions: [String: String] = [
            "index": "{ conn in try await Self._index(conn, title: \(literal(plural))) { \(plural)IndexView(\(many): $0) } }",
            "new": "{ conn in try Self._new(conn, title: \(literal("New \(name)"))) { \(name)NewView(values: $0, errors: $1) } }",
            "create": "{ conn in try await Self._create(conn, title: \(literal("New \(name)")), id: \\.id) { \(name)NewView(values: $0, errors: $1) } }",
            "show": "{ conn in try await Self._show(conn, title: \(literal(name))) { \(name)ShowView(\(one): $0) } }",
            "edit": "{ conn in try await Self._edit(conn, title: \(literal("Edit \(name)")), view: \(name)EditView.init(\(one):values:errors:)) }",
            "update": "{ conn in try await Self._update(conn, title: \(literal("Edit \(name)")), view: \(name)EditView.init(\(one):values:errors:)) }",
            "delete": "{ conn in try await Self._delete(conn) }",
        ]
        let rest = restActions.map { action in
            declared.first { $0.name == action } ?? ActionMethod(name: action, call: conventions[action]!)
        }
        let custom = declared.filter { !restActions.contains($0.name) }

        var decls = members(rest + custom)
        if !declaresType(named: "Context", in: declaration) {
            decls.insert("typealias Context = \(raw: plural)Context", at: 0)
        }
        return decls
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard let structDecl = declaration.as(StructDeclSyntax.self), resourceName(structDecl.name.text) != nil else { return [] }
        return try conformance(of: type, to: "ResourceController", declaration, protocols)
    }

    /// `Bookmark` for `BookmarkController`.
    static func resourceName(_ typeName: String) -> String? {
        guard typeName.hasSuffix("Controller"), typeName.count > "Controller".count else { return nil }
        return String(typeName.dropLast("Controller".count))
    }
}

// MARK: - Shared

struct ActionMethod {
    let name: String
    /// The closure that runs the method on a controller made for the request.
    let call: String
}

/// The struct's instance methods that take no parameters and return
/// `Connection`, except private ones, in declaration order.
func actionMethods(in declaration: some DeclGroupSyntax) -> [ActionMethod] {
    declaration.memberBlock.members.compactMap { member in
        guard let function = member.decl.as(FunctionDeclSyntax.self) else { return nil }
        let modifiers = function.modifiers.map(\.name.tokenKind)
        let excluded: [TokenKind] = [.keyword(.static), .keyword(.class), .keyword(.private), .keyword(.fileprivate)]
        guard !modifiers.contains(where: excluded.contains),
              function.genericParameterClause == nil,
              function.signature.parameterClause.parameters.isEmpty,
              function.signature.returnClause?.type.trimmedDescription == "Connection" else { return nil }
        let name = function.name.text.filter { $0 != "`" }
        let effects = function.signature.effectSpecifiers
        let marks = (effects?.throwsClause != nil ? "try " : "") + (effects?.asyncSpecifier != nil ? "await " : "")
        return ActionMethod(name: name, call: "{ conn in \(marks)Self(conn).`\(name)`() }")
    }
}

/// The action enum, the dispatch `Controller` requires, and the connection
/// each action reads.
func members(_ actions: [ActionMethod]) -> [DeclSyntax] {
    let cases = actions.map { "case `\($0.name)`" }.joined(separator: "\n")
    let dispatch = actions.map { "case .`\($0.name)`: \($0.call)" }.joined(separator: "\n")
    return [
        "enum Action: String, ControllerAction {\n\(raw: cases)\n}",
        "let conn: Connection",
        "init(_ conn: Connection) { self.conn = conn }",
        "static func action(_ action: Action) -> Plug {\nswitch action {\n\(raw: dispatch)\n}\n}",
    ]
}

func conformance(
    of type: some TypeSyntaxProtocol, to name: String, _ declaration: some DeclGroupSyntax, _ protocols: [TypeSyntax]
) throws -> [ExtensionDeclSyntax] {
    guard !protocols.isEmpty, declaration.is(StructDeclSyntax.self) else { return [] }
    return [try ExtensionDeclSyntax("extension \(type.trimmed): \(raw: name) {}")]
}

@discardableResult
func requireStruct(_ declaration: some DeclGroupSyntax, _ node: AttributeSyntax) throws -> StructDeclSyntax {
    guard let structDecl = declaration.as(StructDeclSyntax.self) else {
        throw DiagnosticsError(diagnostics: [Diagnostic(node: node, message: ControllerDiagnostic.notStruct)])
    }
    return structDecl
}

func declaresType(named name: String, in declaration: some DeclGroupSyntax) -> Bool {
    declaration.memberBlock.members.contains { member in
        let decl = member.decl
        return decl.as(TypeAliasDeclSyntax.self)?.name.text == name
            || decl.as(StructDeclSyntax.self)?.name.text == name
            || decl.as(ClassDeclSyntax.self)?.name.text == name
            || decl.as(EnumDeclSyntax.self)?.name.text == name
    }
}

func literal(_ text: String) -> String {
    StringLiteralExprSyntax(content: text).description
}

enum ControllerDiagnostic: DiagnosticMessage {
    case notStruct, noActions, resourceName(String)

    var message: String {
        switch self {
        case .notStruct:
            "A controller is a struct: Roost makes one for each request."
        case .noActions:
            "@Controller found no actions. An action is an instance method that takes no parameters and returns Connection."
        case .resourceName(let name):
            "@Resource names a resource after its controller, such as BookmarkController for Bookmark; rename \(name) to end in Controller."
        }
    }

    var diagnosticID: MessageID { MessageID(domain: "RoostMacros", id: "\(self)") }
    var severity: DiagnosticSeverity { .error }
}

// MARK: - Names

/// The plural roost-cli gives generated types, such as `BookmarksIndexView`.
/// Keep it in step with `pluralize` in roost-cli's FieldParser.swift.
func pluralize(_ word: String) -> String {
    let lower = word.lowercased()
    let irregulars: [String: String] = [
        "person": "people", "child": "children", "man": "men",
        "woman": "women", "mouse": "mice", "goose": "geese",
        "tooth": "teeth", "foot": "feet", "datum": "data",
        "index": "indices", "matrix": "matrices", "vertex": "vertices",
        "ox": "oxen", "quiz": "quizzes", "status": "statuses",
    ]
    if let irregular = irregulars[lower] {
        return word.first?.isUppercase == true ? irregular.prefix(1).uppercased() + irregular.dropFirst() : irregular
    }
    for suffix in ["ies", "ves", "oes", "ses", "xes", "zes", "ches", "shes"] where lower.hasSuffix(suffix) {
        return word
    }
    if lower.hasSuffix("s") && !lower.hasSuffix("ss") && !lower.hasSuffix("us") && !lower.hasSuffix("is") && lower.count >= 4 {
        return word
    }
    if lower.hasSuffix("ss") || lower.hasSuffix("sh") || lower.hasSuffix("ch") || lower.hasSuffix("x") || lower.hasSuffix("z") {
        return word + "es"
    }
    if lower.hasSuffix("us") { return String(word.dropLast(2)) + "i" }
    if lower.hasSuffix("is") { return String(word.dropLast(2)) + "es" }
    if lower.hasSuffix("y") && !["ay", "ey", "oy", "uy"].contains(where: lower.hasSuffix) {
        return String(word.dropLast()) + "ies"
    }
    if lower.hasSuffix("f") { return String(word.dropLast()) + "ves" }
    if lower.hasSuffix("fe") { return String(word.dropLast(2)) + "ves" }
    return word + "s"
}

func lowerFirst(_ word: String) -> String {
    word.prefix(1).lowercased() + word.dropFirst()
}
