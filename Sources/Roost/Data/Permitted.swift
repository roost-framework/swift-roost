import Foundation
import Nexus
import Spectro

/// The fields of `Model` a request may set, like Ecto's `cast` or Rails'
/// strong parameters.
///
/// List the permitted properties once, then decode them from HTML forms and
/// JSON bodies into ``Changes``:
///
/// ```swift
/// struct BookmarksContext {
///     static let permitted = Permitted<Bookmark>(\.title, \.url, \.note, \.read)
///     // ...
/// }
///
/// let changes = try conn.permit(BookmarksContext.permitted)
/// let bookmark = try await context.create(changes)
/// ```
///
/// A request can't set a field the list leaves out, such as `userId`. The
/// parameter names are the property names; a JSON body may also use the
/// snake_case names `@Schema` writes, such as `read_at` for `readAt`, so a
/// client can send back a record it read. Each field decodes as its
/// property's type, the way ``Nexus/Connection/permit(_:decoder:)-(T.Type,_)`` decodes a
/// struct with the same properties: an unchecked checkbox is `false`, and a
/// missing nonoptional field without a declared default is an error.
/// Other fields with a written Swift default keep their value when omitted.
///
/// A missing optional field is `nil` in a form, which sends every field it
/// shows. In a JSON body it's left out of the changes, so a partial update
/// keeps the stored value; send `null` to clear it. Use ``partial`` to leave
/// every omitted field alone, for both forms and JSON.
///
/// An edit page fills its form from the record with the same list,
/// ``FormValues/init(_:_:errors:)``, so a field added here can't be
/// forgotten on that page.
public struct Permitted<Model: Schema>: Sendable {
    fileprivate struct Field: Sendable {
        let name: String
        let omitWhenMissing: Bool
        let text: @Sendable (Model) -> String
        let form: @Sendable (FormValues, inout Changes<Model>) throws -> Void
        let json: @Sendable (KeyedDecodingContainer<FieldKey>, Bool, inout Changes<Model>) throws -> Void
    }

    fileprivate let fields: [Field]
    private var onlySubmitted = false

    /// Permits the properties `fields` refer to.
    public init<each Value: Decodable & Sendable>(_ fields: repeat WritableKeyPath<Model, each Value> & Sendable) {
        var list: [Field] = []
        for field in repeat each fields {
            list.append(Field(field))
        }
        self.fields = list
    }

    /// The permitted parameter names.
    public var names: [String] { fields.map(\.name) }

    /// Decode only submitted fields, including when a nonoptional property has a default.
    /// A missing checkbox is omitted too. Submit false explicitly to uncheck it.
    /// An empty optional form value or JSON null still clears the field.
    ///
    ///     let changes = try conn.permit(Bookmark.editable.partial)
    public var partial: Self {
        var copy = self
        copy.onlySubmitted = true
        return copy
    }

    func decode(_ values: FormValues) throws -> Changes<Model> {
        var changes = Changes<Model>()
        var errors = ValidationErrors()
        for field in fields {
            if (onlySubmitted || field.omitWhenMissing) && values.values[field.name] == nil { continue }
            do {
                try field.form(values, &changes)
            } catch let error as ValidationErrors {
                errors.merge(error)
            }
        }
        guard errors.isValid else { throw errors }
        return changes
    }

    fileprivate func decode(from decoder: any Decoder) throws -> Changes<Model> {
        let container = try decoder.container(keyedBy: FieldKey.self)
        var changes = Changes<Model>()
        var errors = ValidationErrors()
        for field in fields {
            do {
                try field.json(container, onlySubmitted, &changes)
            } catch let error as DecodingError {
                errors.merge(try ValidationErrors(error))
            }
        }
        guard errors.isValid else { throw errors }
        return changes
    }
}

extension Permitted.Field {
    init<Value: Decodable & Sendable>(_ keyPath: WritableKeyPath<Model, Value> & Sendable) {
        let name = Changes<Model>.name(of: keyPath)
        let column = Model.column(for: keyPath)
        self.name = name
        // A missing checkbox on a complete HTML form is an explicit false.
        let hasDefault = Model._fieldsWithWrittenDefaults.contains(name)
        omitWhenMissing = hasDefault && Value.self != Bool.self
        text = { record in FormValues.text(of: record[keyPath: keyPath]) }
        form = { values, changes in
            changes.set(keyPath, to: try values.decode(name, as: Value.self))
        }
        json = { container, onlySubmitted, changes in
            guard let key = FieldKey.matching(name, column: column, in: container) else {
                if onlySubmitted || hasDefault || Value.self is any OptionalValue.Type { return }
                changes.set(keyPath, to: try container.decode(Value.self, forKey: FieldKey(name)))
                return
            }
            do {
                changes.set(keyPath, to: try container.decode(Value.self, forKey: key))
            } catch let error as DecodingError {
                // Errors name the property, whichever spelling the body used.
                throw error.renamingField(key.stringValue, to: name)
            }
        }
    }
}

extension Connection {
    /// Decodes the fields `permitted` lists into ``Changes``.
    ///
    /// ```swift
    /// static func update(_ conn: Connection) async throws -> Connection {
    ///     let id: UUID = try conn.requireParam("id")
    ///     let changes = try conn.permit(Bookmark.editable)
    ///     ...
    /// }
    /// ```
    ///
    /// Parameters come from the same places as ``permit(_:decoder:)-(T.Type,_)``: the
    /// body of a JSON request, otherwise the query, form, and path
    /// parameters. Unlike decoding a struct, which stops at the first
    /// problem, every missing or invalid field is reported.
    ///
    /// - Throws: ``ValidationErrors`` naming each missing or invalid field.
    ///   A malformed JSON body throws `NexusHTTPError(.badRequest)`.
    public func permit<Model: Schema>(
        _ permitted: Permitted<Model>,
        decoder: JSONDecoder = JSONDecoder()
    ) throws -> Changes<Model> {
        guard isJSONRequest else {
            return try permitted.decode(FormValues(roost_formParameters))
        }
        guard case .buffered(let data) = requestBody, !data.isEmpty else {
            throw NexusHTTPError(.badRequest, message: "Missing request body")
        }
        do {
            return try PermittedDecoding.$fields.withValue(permitted) {
                try decoder.decode(PermittedBody<Model>.self, from: data).changes
            }
        } catch let error as DecodingError {
            throw try ValidationErrors(error)
        }
    }
}

extension FormValues {
    /// The text a form shows for each field of `record` that `permitted`
    /// lists, like Phoenix's `to_form` on a record's changeset.
    ///
    /// ```swift
    /// let form = FormValues(bookmark, Bookmark.editable)
    /// form[\Bookmark.title].value  // "Pie"
    /// ```
    ///
    /// An edit page built this way shows every permitted field, so a field
    /// added to `permitted` can't be left out of it: a field missing from a
    /// hand-written list would show empty, and saving the form would clear
    /// it. Each value is written as ``decode(_:as:)`` reads it back: a `nil`
    /// optional is empty, a `Bool` is `true` or `false`, a date is ISO 8601,
    /// `Data` is base64, and numbers and arrays are JSON.
    public init<Model: Schema>(_ record: Model, _ permitted: Permitted<Model>, errors: ValidationErrors = ValidationErrors()) {
        var values: [String: String] = [:]
        for field in permitted.fields {
            values[field.name] = field.text(record)
        }
        self.init(values, errors: errors)
    }

    /// `value` as the form text ``decode(_:as:)`` reads back.
    static func text<Value>(of value: Value) -> String {
        if let optional = value as? any OptionalValue, optional.isNone { return "" }
        guard let encodable = value as? any Encodable else { return String(describing: value) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(FormValues.dateText(date))
        }
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(encodable) else { return String(describing: value) }
        // Strings, UUIDs, dates and Data are JSON strings; the form shows their text.
        if let string = try? JSONDecoder().decode(String.self, from: data) { return string }
        return String(decoding: data, as: UTF8.self)
    }

    /// Decodes the fields `permitted` lists into ``Changes``, with the same
    /// conversions as ``decode(_:as:)``.
    ///
    /// ```swift
    /// let changes = try FormValues(["title": "Pie", "url": "https://example.com", "note": ""])
    ///     .decode(Bookmark.editable)
    /// ```
    ///
    /// - Throws: ``ValidationErrors`` naming each missing or invalid field.
    public func decode<Model: Schema>(_ permitted: Permitted<Model>) throws -> Changes<Model> {
        try permitted.decode(self)
    }
}

/// The permitted fields of the enclosing `permit` call. `JSONDecoder` only
/// constructs a type, so the fields travel in a task local rather than in the
/// caller's shared decoder's `userInfo`.
private enum PermittedDecoding {
    @TaskLocal static var fields: (any Sendable)?
}

private struct PermittedBody<Model: Schema>: Decodable {
    let changes: Changes<Model>

    init(from decoder: any Decoder) throws {
        guard let fields = PermittedDecoding.fields as? Permitted<Model> else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [], debugDescription: "Decode request bodies with Connection.permit(_:decoder:)."))
        }
        changes = try fields.decode(from: decoder)
    }
}

private struct FieldKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }

    /// Accept the property name, its mapped column, and the historical snake_case spellings.
    static func matching(_ name: String, column: String, in container: KeyedDecodingContainer<FieldKey>) -> FieldKey? {
        for candidate in [name, column, schemaSnakeCase(name), acronymSnakeCase(name)] {
            let key = FieldKey(candidate)
            if container.contains(key) { return key }
        }
        return nil
    }

    /// `@Schema`'s rule: an underscore before every uppercase letter.
    private static func schemaSnakeCase(_ name: String) -> String {
        var result = ""
        for (index, character) in name.enumerated() {
            if character.isUppercase && index > 0 { result += "_" }
            result += character.lowercased()
        }
        return result
    }

    /// An underscore where a lowercase letter or digit meets an uppercase one.
    private static func acronymSnakeCase(_ name: String) -> String {
        var result = ""
        var previous: Character?
        for character in name {
            if character.isUppercase, let previous, previous.isLowercase || previous.isNumber { result += "_" }
            result += character.lowercased()
            previous = character
        }
        return result
    }
}

extension DecodingError {
    /// This error with the top-level field `alias` in its path named `name` instead.
    fileprivate func renamingField(_ alias: String, to name: String) -> DecodingError {
        guard alias != name else { return self }
        func renamed(_ context: Context) -> Context {
            var path = context.codingPath
            if path.first?.stringValue == alias { path[0] = FieldKey(name) }
            return Context(codingPath: path, debugDescription: context.debugDescription,
                           underlyingError: context.underlyingError)
        }
        switch self {
        case .typeMismatch(let type, let context): return .typeMismatch(type, renamed(context))
        case .valueNotFound(let type, let context): return .valueNotFound(type, renamed(context))
        case .keyNotFound(let key, let context): return .keyNotFound(key, renamed(context))
        case .dataCorrupted(let context): return .dataCorrupted(renamed(context))
        @unknown default: return self
        }
    }
}

private protocol OptionalValue {
    var isNone: Bool { get }
}

extension Optional: OptionalValue {
    fileprivate var isNone: Bool { self == nil }
}
