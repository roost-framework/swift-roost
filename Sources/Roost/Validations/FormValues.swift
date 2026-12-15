import ESWLive
import Foundation
import Spectro

/// Cast URL-encoded form values without discarding the submitted text.
/// Keep `values` when rendering validation errors; never reconstruct invalid input
/// from a partially decoded model. Checkboxes omitted by browsers decode to false.
public struct FormValues: Sendable {
    public let values: [String: String]
    public let errors: ValidationErrors

    public init(_ values: [String: String], errors: ValidationErrors = ValidationErrors()) {
        self.values = values
        self.errors = errors
    }

    /// The fields of a live event, each with its last value, as a submitted
    /// form's are: a checkbox sends a hidden `false` before its `true`.
    ///
    /// ```swift
    /// let changes = try FormValues(event).decode(MonitorsContext.permitted)
    /// ```
    public init(_ event: LiveEvent, errors: ValidationErrors = ValidationErrors()) {
        self.init(event.values.compactMapValues(\.last), errors: errors)
    }

    /// The original text and errors, suitable for `<.input field={form["title"]} ... />`.
    public subscript(_ name: String) -> FormInput {
        FormInput(name: name, value: values[name] ?? "", errors: errors[name])
    }

    /// The field `Permitted` and validation errors name with the same key
    /// path, for `<.input field={form[\Bookmark.title]} ... />`. A renamed
    /// property then fails to compile instead of showing an empty input.
    public subscript<Model: Schema, Value>(_ field: KeyPath<Model, Value>) -> FormInput {
        self[Changes<Model>.name(of: field)]
    }

    public func decode<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
        let raw = values[name]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
                return date
            }
            return try Date.ISO8601FormatStyle().parse(text)
        }

        if raw == nil || raw == "" {
            if let optional = try? decoder.decode(T.self, from: Data("null".utf8)) { return optional }
            if T.self == Bool.self, let unchecked = false as? T { return unchecked }
        }
        if let raw {
            if T.self == Bool.self || T.self == Bool?.self {
                let booleans = ["on": true, "true": true, "1": true, "off": false, "false": false, "0": false]
                if let value = booleans[raw.lowercased()],
                   let decoded = try? decoder.decode(T.self, from: JSONEncoder().encode(value)) { return decoded }
            } else {
                // String, UUID, ISO date and base64 Data are JSON string values.
                if let decoded = try? decoder.decode(T.self, from: JSONEncoder().encode(raw)) { return decoded }
                // Numbers and arrays use JSON's typed representation.
                if let decoded = try? decoder.decode(T.self, from: Data(raw.utf8)) { return decoded }
            }
        }
        var errors = ValidationErrors()
        errors.add(field: name, raw == nil ? "can't be blank" : "is invalid")
        throw errors
    }
}

extension FormValues {
    /// ISO 8601 text for editing a stored timestamp, including PostgreSQL microseconds.
    static func dateText(_ date: Date) -> String {
        let seconds = date.timeIntervalSinceReferenceDate
        let whole = seconds.rounded(.down)
        let nanos = Int(((seconds - whole) * 1_000_000_000).rounded())
        let instant = Date(timeIntervalSinceReferenceDate: nanos == 1_000_000_000 ? whole + 1 : whole)
        let base = instant.formatted(.iso8601)
        guard nanos > 0, nanos < 1_000_000_000 else { return base }
        var fraction = String(format: "%09d", nanos)
        while fraction.last == "0" { fraction.removeLast() }
        return base.dropLast() + "." + fraction + "Z"
    }
}
