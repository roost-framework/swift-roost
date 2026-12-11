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
        guard let controller = ControllerDecl(declaration, node, resource: false, context) else { return [] }
        guard !controller.actions.isEmpty else {
            context.diagnose(Diagnostic(node: node, message: ControllerDiagnostic.noActions))
            return []
        }
        return controller.members(controller.actions)
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard let controller = ControllerDecl(declaration, node, resource: false, context, report: false),
              !controller.actions.isEmpty else { return [] }
        return try conformance(of: type, to: "Controller", protocols)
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
        guard let controller = ControllerDecl(declaration, node, resource: true, context),
              let name = controller.resourceName else { return [] }
        guard let excluded = excluded(node) else {
            context.diagnose(Diagnostic(node: node, message: ControllerDiagnostic.exceptLiteral))
            return []
        }
        let plural = pluralize(name)
        let one = lowerFirst(name)
        let many = lowerFirst(plural)
        let human = humanize(name)

        // Each convention is a method of the struct, so a method of the same name
        // anywhere else, such as in an extension, fails to compile instead of
        // being skipped.
        let conventions: [String: String] = [
            "index": "try await Self._index(conn, title: \(literal(humanize(plural)))) { \(plural)IndexView(\(many): $0) }",
            "new": "try Self._new(conn, title: \(literal("New \(human)"))) { \(name)NewView(values: $0, errors: $1) }",
            "create": "try await Self._create(conn, title: \(literal("New \(human)")), id: \\.id) { \(name)NewView(values: $0, errors: $1) }",
            "show": "try await Self._show(conn, title: \(literal(human))) { \(name)ShowView(\(one): $0) }",
            "edit": "try await Self._edit(conn, title: \(literal("Edit \(human)")), view: \(name)EditView.init(\(one):values:errors:))",
            "update": "try await Self._update(conn, title: \(literal("Edit \(human)")), view: \(name)EditView.init(\(one):values:errors:))",
            "delete": "try await Self._delete(conn)",
        ]
        // An excluded action gets no convention and no case, unless the struct declares it.
        let missing = restActions.filter { action in
            !excluded.contains(action) && !controller.actions.contains { $0.name == action }
        }
        let rest = restActions.compactMap { action in
            controller.actions.first { $0.name == action }
                ?? (excluded.contains(action) ? nil : ActionMethod(
                    name: action, call: action == "new" ? "try Self(conn).`new`()" : "try await Self(conn).`\(action)`()"))
        }
        let custom = controller.actions.filter { !restActions.contains($0.name) }

        var decls = controller.members(rest + custom)
        for action in missing {
            let effects = action == "new" ? "throws" : "async throws"
            decls.append("func `\(raw: action)`() \(raw: effects) -> Connection {\n\(raw: conventions[action]!)\n}")
        }
        if !controller.declares("Context") {
            decls.insert("\(raw: controller.access)typealias Context = \(raw: plural)Context", at: 0)
        }
        if !controller.declares("flash") {
            let flash = ["created", "updated", "deleted"].map { "\($0): \(literal("\(human) \($0)"))" }.joined(separator: ", ")
            decls.append("\(raw: controller.access)nonisolated static var flash: ResourceFlash { ResourceFlash(\(raw: flash)) }")
        }
        // roost-cli routes the resource at `/bookmarks`.
        if !controller.declares("resourcePath") {
            decls.append("\(raw: controller.access)nonisolated static var resourcePath: String { \(raw: literal("/" + many)) }")
        }
        if !controller.declares("Path") && !controller.declares("path") {
            decls += paths(served: Set(rest.map(\.name)), access: controller.access)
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
        guard ControllerDecl(declaration, node, resource: true, context, report: false) != nil,
              excluded(node) != nil else { return [] }
        return try conformance(of: type, to: "ResourceController", protocols)
    }

    /// A `Path` case for each page the controller's actions serve, and the
    /// `path(_:)` that builds it under `resourcePath`.
    static func paths(served: Set<String>, access: String) -> [DeclSyntax] {
        var pages: [(case: String, build: String)] = []
        if served.contains("index") || served.contains("create") {
            pages.append(("index", "case .index: Self._path(resourcePath)"))
        }
        if served.contains("new") { pages.append(("new", #"case .new: Self._path(resourcePath, "new")"#)) }
        if !served.isDisjoint(with: ["show", "update", "delete"]) {
            pages.append(("show(Context.ID)", "case .show(let id): Self._path(resourcePath, id: id)"))
        }
        if served.contains("edit") {
            pages.append(("edit(Context.ID)", #"case .edit(let id): Self._path(resourcePath, id: id, "edit")"#))
        }
        let cases = pages.map { "case \($0.case)" }.joined(separator: "\n")
        let builds = pages.map(\.build).joined(separator: "\n")
        return [
            "\(raw: access)nonisolated enum Path: Sendable {\n\(raw: cases)\n}",
            "\(raw: access)nonisolated static func path(_ path: Path) -> String {\nswitch path {\n\(raw: builds)\n}\n}",
        ]
    }

    /// The actions `@Resource(except: [.index])` names. `nil` when the argument isn't an
    /// array literal of action names: the macro reads source, not values.
    static func excluded(_ node: AttributeSyntax) -> Set<String>? {
        guard let argument = node.arguments?.as(LabeledExprListSyntax.self)?.first(where: { $0.label?.text == "except" })
        else { return [] }
        guard let array = argument.expression.as(ArrayExprSyntax.self) else { return nil }
        var names: Set<String> = []
        for element in array.elements {
            guard let member = element.expression.as(MemberAccessExprSyntax.self) else { return nil }
            names.insert(member.declName.baseName.text.filter { $0 != "`" })
        }
        return names
    }
}

// MARK: - Shared

struct ActionMethod {
    let name: String
    /// The expression `_perform` runs for the action, on a controller made for the request.
    let call: String
}

/// What the macros read from the struct they're attached to. Creating one
/// reports the struct's problems, and fails when any is an error, so neither
/// role expands a struct that can't compile.
struct ControllerDecl {
    let declaration: StructDeclSyntax
    /// `public ` or `package ` when the struct is, so its conformance's members can be too.
    let access: String
    /// The struct's instance methods that take no parameters and return a
    /// `Connection`, except private ones, in declaration order.
    let actions: [ActionMethod]
    /// `Bookmark` for `BookmarkController`.
    let resourceName: String?

    /// - Parameter report: Whether to report problems to `context`. Only the
    ///   member role reports them, so each appears once.
    init?(
        _ declaration: some DeclGroupSyntax, _ node: AttributeSyntax, resource: Bool,
        _ context: some MacroExpansionContext, report: Bool = true
    ) {
        var diagnostics: [Diagnostic] = []
        defer { if report { diagnostics.forEach(context.diagnose) } }
        guard let structDecl = declaration.as(StructDeclSyntax.self) else {
            diagnostics.append(Diagnostic(node: node, message: ControllerDiagnostic.notStruct))
            return nil
        }
        self.declaration = structDecl
        access = structDecl.modifiers.first { ["public", "package"].contains($0.name.text) }.map { "\($0.name.text) " } ?? ""

        let typeName = structDecl.name.text
        resourceName = typeName.hasSuffix("Controller") && typeName.count > "Controller".count
            ? String(typeName.dropLast("Controller".count)) : nil
        if resource && resourceName == nil {
            diagnostics.append(Diagnostic(node: node, message: ControllerDiagnostic.resourceName(typeName)))
        }

        var actions: [ActionMethod] = []
        var others: [FunctionDeclSyntax] = []
        for function in structDecl.memberBlock.members.flatMap(\.conditionalFunctions) where function.isAction {
            diagnostics.append(Diagnostic(node: function.name, message: ControllerDiagnostic.conditionalAction(function.actionName)))
        }
        for member in structDecl.memberBlock.members {
            if let variable = member.decl.as(VariableDeclSyntax.self), !variable.isStatic,
               let stored = variable.bindings.first(where: { $0.accessorBlock == nil && $0.initializer == nil }) {
                diagnostics.append(Diagnostic(node: variable, message: ControllerDiagnostic.storedProperty(stored.pattern.trimmedDescription)))
            } else if let initializer = member.decl.as(InitializerDeclSyntax.self) {
                diagnostics.append(Diagnostic(node: initializer.initKeyword, message: ControllerDiagnostic.initializer))
            } else if let function = member.decl.as(FunctionDeclSyntax.self) {
                guard function.isAction else {
                    others.append(function)
                    continue
                }
                if function.modifiers.contains(where: { $0.name.tokenKind == .keyword(.mutating) }) {
                    diagnostics.append(Diagnostic(node: function.name, message: ControllerDiagnostic.mutatingAction))
                }
                if actions.contains(where: { $0.name == function.actionName }) {
                    diagnostics.append(Diagnostic(node: function.name, message: ControllerDiagnostic.duplicateAction(function.actionName)))
                }
                actions.append(ActionMethod(function))
            }
        }
        self.actions = actions

        if resource {
            for function in others where ResourceMacro.restActions.contains(function.actionName)
                && !actions.contains(where: { $0.name == function.actionName }) {
                // Without parameters, the method would clash with the convention's.
                // With them, it's a helper, unless it returns a Connection like a
                // hand-written action such as `static func show(_ conn:)`.
                if function.signature.parameterClause.parameters.isEmpty {
                    diagnostics.append(Diagnostic(node: function.name, message: ControllerDiagnostic.clashingConvention(function.actionName)))
                } else if function.returnsConnection {
                    diagnostics.append(Diagnostic(node: function.name, message: ControllerDiagnostic.ignoredReplacement(function.actionName)))
                }
            }
        }
        if diagnostics.contains(where: { $0.diagMessage.severity == .error }) { return nil }
    }

    func declares(_ name: String) -> Bool {
        declaration.memberBlock.members.contains { member in
            let decl = member.decl
            return decl.as(TypeAliasDeclSyntax.self)?.name.text == name
                || decl.as(StructDeclSyntax.self)?.name.text == name
                || decl.as(ClassDeclSyntax.self)?.name.text == name
                || decl.as(EnumDeclSyntax.self)?.name.text == name
                || decl.as(FunctionDeclSyntax.self)?.name.text == name
                || decl.as(VariableDeclSyntax.self)?.bindings.contains { $0.pattern.trimmedDescription == name } == true
        }
    }

    /// The action enum, the dispatch `Controller` requires, and the connection
    /// each action reads.
    ///
    /// `_perform` is async and a member of the struct, so it calls the action
    /// in the struct's isolation, such as the main actor's when the module
    /// isolates its code to it by default, and its `await` is never unneeded.
    func members(_ actions: [ActionMethod]) -> [DeclSyntax] {
        let cases = actions.map { "case `\($0.name)`" }.joined(separator: "\n")
        let dispatch = actions.map { "case .`\($0.name)`: \($0.call)" }.joined(separator: "\n")
        return [
            "\(raw: access)enum Action: String, ControllerAction {\n\(raw: cases)\n}",
            "\(raw: access)let conn: Connection",
            "init(_ conn: Connection) { self.conn = conn }",
            "\(raw: access)nonisolated static func action(_ action: Action) -> Plug {\n{ conn in try await _perform(action, conn) }\n}",
            "private static func _perform(_ action: Action, _ conn: Connection) async throws -> Connection {\nswitch action {\n\(raw: dispatch)\n}\n}",
        ]
    }
}

extension FunctionDeclSyntax {
    var actionName: String { name.text.filter { $0 != "`" } }

    /// An instance method that isn't private, takes no parameters, and returns `Connection`.
    var isAction: Bool {
        let excluded: [TokenKind] = [.keyword(.static), .keyword(.class), .keyword(.private), .keyword(.fileprivate)]
        return !modifiers.contains { excluded.contains($0.name.tokenKind) }
            && genericParameterClause == nil
            && signature.parameterClause.parameters.isEmpty
            && returnsConnection
    }

    var returnsConnection: Bool {
        ["Connection", "Nexus.Connection"].contains(signature.returnClause?.type.trimmedDescription)
    }
}

extension MemberBlockItemSyntax {
    /// The functions inside an `#if` member, in every clause.
    var conditionalFunctions: [FunctionDeclSyntax] {
        guard let ifConfig = decl.as(IfConfigDeclSyntax.self) else { return [] }
        return ifConfig.clauses.flatMap { clause -> [FunctionDeclSyntax] in
            guard let members = clause.elements?.as(MemberBlockItemListSyntax.self) else { return [] }
            return members.flatMap { member in
                (member.decl.as(FunctionDeclSyntax.self).map { [$0] } ?? []) + member.conditionalFunctions
            }
        }
    }
}

extension VariableDeclSyntax {
    var isStatic: Bool { modifiers.contains { [.keyword(.static), .keyword(.class)].contains($0.name.tokenKind) } }
}

extension ActionMethod {
    init(_ function: FunctionDeclSyntax) {
        let effects = function.signature.effectSpecifiers
        let marks = (effects?.throwsClause != nil ? "try " : "") + (effects?.asyncSpecifier != nil ? "await " : "")
        self.init(name: function.actionName, call: "\(marks)Self(conn).`\(function.actionName)`()")
    }
}

/// A nonisolated conformance, so routes can use it from any isolation, even
/// when the module isolates the struct to the main actor by default. Its
/// members that witness requirements are nonisolated too, and `_perform`
/// still runs the actions in the struct's isolation.
func conformance(of type: some TypeSyntaxProtocol, to name: String, _ protocols: [TypeSyntax]) throws -> [ExtensionDeclSyntax] {
    guard !protocols.isEmpty else { return [] }
    return [try ExtensionDeclSyntax("extension \(type.trimmed): nonisolated \(raw: name) {}")]
}

func literal(_ text: String) -> String {
    StringLiteralExprSyntax(content: text).description
}

enum ControllerDiagnostic: DiagnosticMessage {
    case notStruct, noActions, resourceName(String), storedProperty(String), initializer, mutatingAction
    case duplicateAction(String), conditionalAction(String), clashingConvention(String), ignoredReplacement(String)
    case exceptLiteral

    var message: String {
        switch self {
        case .notStruct:
            "A controller is a struct: Roost makes one for each request."
        case .noActions:
            "@Controller found no actions. An action is an instance method that takes no parameters and returns Connection."
        case .resourceName(let name):
            "@Resource names a resource after its controller, such as BookmarkController for Bookmark; rename \(name) to end in Controller."
        case .storedProperty(let name):
            "A controller holds no stored properties: Roost makes one for each request, with only conn. Make \(name) computed, or read it from conn."
        case .initializer:
            "Roost makes the controller for each request with init(_ conn:); remove this initializer."
        case .mutatingAction:
            "An action can't be mutating: Roost makes a new controller for each request."
        case .duplicateAction(let name):
            "\(name) is declared more than once; an action is a single method."
        case .conditionalAction(let name):
            "The macro can't see \(name) inside #if, so it wouldn't be an action; move it out of #if."
        case .clashingConvention(let action):
            "\(action) clashes with the \(action) action @Resource writes; to replace it, make it an instance method that isn't private and returns Connection."
        case .ignoredReplacement(let action):
            "\(action) doesn't replace @Resource's \(action): a replacement is an instance method that isn't private, takes no parameters, and returns Connection."
        case .exceptLiteral:
            "@Resource reads the actions of except: from the source; write them as an array literal, such as [.index]."
        }
    }

    var diagnosticID: MessageID {
        let id = switch self {
        case .notStruct: "notStruct"
        case .noActions: "noActions"
        case .resourceName: "resourceName"
        case .storedProperty: "storedProperty"
        case .initializer: "initializer"
        case .mutatingAction: "mutatingAction"
        case .duplicateAction: "duplicateAction"
        case .conditionalAction: "conditionalAction"
        case .clashingConvention: "clashingConvention"
        case .ignoredReplacement: "ignoredReplacement"
        case .exceptLiteral: "exceptLiteral"
        }
        return MessageID(domain: "RoostMacros", id: id)
    }

    var severity: DiagnosticSeverity {
        if case .ignoredReplacement = self { .warning } else { .error }
    }
}

// MARK: - Names

/// The plural roost-cli gives generated types, such as `BookmarksIndexView`.
/// Keep it in step with `pluralize` in roost-cli's FieldParser.swift: both are
/// tested against the same word list, in ControllerMacroTests and roost-cli's
/// FieldParserTests.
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
    if irregulars.values.contains(lower) { return word }
    for suffix in ["ies", "ves", "oes", "ses", "xes", "zes", "ches", "shes"] where lower.hasSuffix(suffix) {
        return word
    }
    if lower.hasSuffix("s") && !lower.hasSuffix("ss") && !lower.hasSuffix("us") && !lower.hasSuffix("is") && lower.count >= 4 {
        return word
    }
    if lower.hasSuffix("ss") || lower.hasSuffix("us") || lower.hasSuffix("sh") || lower.hasSuffix("ch")
        || lower.hasSuffix("x") || lower.hasSuffix("z")
    {
        return word + "es"
    }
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

/// A type name as words, as Phoenix's `human_singular`: `ReadingList` reads
/// "Reading list", and an acronym keeps its case, so `HTTPLog` reads "HTTP log".
func humanize(_ name: String) -> String {
    var words: [String] = []
    let characters = Array(name)
    for (index, character) in characters.enumerated() {
        let previous = index > 0 ? characters[index - 1] : nil
        let next = index + 1 < characters.count ? characters[index + 1] : nil
        let startsWord = character.isUppercase && previous.map {
            $0.isLowercase || ($0.isUppercase && next?.isLowercase == true)
        } == true
        if words.isEmpty || startsWord { words.append("") }
        words[words.count - 1].append(character)
    }
    return words.enumerated().map { index, word in
        index == 0 || (word.count > 1 && word == word.uppercased()) ? word : word.lowercased()
    }.joined(separator: " ")
}
