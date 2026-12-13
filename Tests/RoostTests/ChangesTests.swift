import Foundation
import Nexus
import NexusTest
import Testing

@testable import Roost

// MARK: - Fixtures

@Schema("notes")
struct Note {
    @ID var id: UUID
    @ForeignKey var ownerId: UUID
    @Column var title: String
    @Column var body: String?
    @Column var pinned: Bool
    @Column var rating: Int
    @Timestamp var updatedAt: Date
}

extension Note {
    static let editable = Permitted<Note>(\.title, \.body, \.pinned, \.rating)

    /// Writable, but not a column.
    var shoutedTitle: String {
        get { title.uppercased() }
        set { title = newValue }
    }
}

/// Multi-word properties, which `@Schema` encodes in snake_case.
@Schema("reminders")
struct Reminder {
    @ID var id: UUID
    @Column var remindAt: String?
    @Column var contactID: String
}

@Schema("display_profiles")
private struct DisplayProfile {
    @ID var id: UUID
    @Column("display_name") var name: String = ""
}

@Schema("draft_monitors")
private struct DraftMonitor {
    @ID var id: UUID
    @Column var kind: String = "http"
    @Column var enabled: Bool = true
}

@Schema("archived_notes")
struct ArchivedNote {
    @ID var id: UUID
    @ForeignKey var ownerId: UUID
    @Column var title: String
    @SoftDelete var deletedAt: Date?
}

/// A column of each type a generated form edits.
@Schema("gadgets")
struct Gadget {
    @ID var id: UUID
    @Column var name: String
    @Column var note: String?
    @Column var active: Bool
    @Column var count: Int
    @Column var price: Double
    @Column var releasedAt: Date
    @Column var serial: UUID
    @Column var tags: [String]
    @Column var blob: Data
}

extension Gadget {
    static let editable = Permitted<Gadget>(
        \.name, \.note, \.active, \.count, \.price, \.releasedAt, \.serial, \.tags, \.blob)
}

private func isNotFound(_ error: any Error) -> Bool {
    if case SpectroError.notFound(schema: _, id: _) = error { return true }
    return false
}

// MARK: - Changes

@Suite("Changes")
struct ChangesTests {

    @Test func modelChangesetKeepsOmittedFieldsAndExplicitNullDistinct() throws {
        let changes = Changes<Note>().setting(\.body, to: nil)
        let insert = try changes.changeset()
        #expect(insert.action == .insert)
        #expect(Set(insert.changes.keys) == ["body"])
        let update = try changes.changeset(for: Note())
        #expect(update.action == .update)
        #expect(update.data != nil)
        #expect(throws: SpectroError.self) { try Changes<Note>().setting(\.shoutedTitle, to: "x").changeset() }
    }

    @Test func previewUsesTheSameRulesAndFieldErrorsAsSave() async throws {
        let changes = try FormValues(["title": "  "]).decode(Note.editable.partial)
        let write = try changes.changeset().validateRequired(\.title).addError(\.body, message: "reserved")
        let errors = try #require(throws: ValidationErrors.self) { try write.requireValid() }
        #expect(errors["title"] == ["can't be blank"])
        #expect(errors["body"] == ["reserved"])
        var stored = Note()
        stored.title = "Stored"
        let update = try Changes<Note>().changeset(for: stored).validateRequired(\.title)
        try update.requireValid()
    }

    @Test(.enabled(if: PostgresTestDatabase.database != nil))
    func scopedSavesPreserveRulesAndTheOwnerPredicate() async throws {
        let database = try #require(PostgresTestDatabase.database)
        let client = try SpectroClient(configuration: database.spectroConfiguration())
        do {
            try await client.sandbox { repo in
                try await repo.executeRawSQL("""
                    CREATE TEMP TABLE notes (
                        id uuid PRIMARY KEY DEFAULT gen_random_uuid(), owner_id uuid NOT NULL,
                        title text UNIQUE, body text, pinned bool DEFAULT false, rating integer DEFAULT 0,
                        updated_at timestamptz NOT NULL)
                    """)
                let owner = UUID(), stranger = UUID()
                let notes = repo.scoped(\Note.ownerId, to: owner)
                let other = repo.scoped(\Note.ownerId, to: stranger)
                let input = try FormValues(["title": "First", "body": "Text"]).decode(Note.editable.partial)
                let create = try input.changeset().validateRequired(\.title)
                    .uniqueConstraint(\.title, name: "notes_title_key")
                let saved = try await notes.save(create)
                #expect(saved.ownerId == owner)
                let clear = try FormValues(["body": ""]).decode(Note.editable.partial)
                let edit = try clear.changeset(for: saved).validateRequired(\.title).prepareChanges { write, _ in
                    write.putChange(\.ownerId, stranger).putChange(\.rating, 3)
                }
                let updated = try await notes.save(edit)
                #expect(updated.body == nil && updated.title == "First" && updated.rating == 3)
                #expect(updated.ownerId == owner)
                await #expect(performing: { try await other.save(edit) }, throws: isNotFound)
                let invalid = create.addError(\.title, message: "reserved")
                let rejected = await #expect(throws: ValidationErrors.self) { try await notes.save(invalid) }
                #expect(rejected?["title"] == ["reserved"])
                let duplicate = await #expect(throws: ValidationErrors.self) { try await notes.save(create) }
                #expect(duplicate?["title"] == ["has already been taken"])
            }
        } catch {
            await client.shutdown()
            throw error
        }
        await client.shutdown()
    }

    @Test(.enabled(if: PostgresTestDatabase.database != nil))
    func modelChangesetsCarryConstraintsAndHooksThroughTheWrite() async throws {
        let database = try #require(PostgresTestDatabase.database)
        let client = try SpectroClient(configuration: database.spectroConfiguration())
        do {
            try await client.sandbox { repo in
                try await repo.executeRawSQL("""
                    CREATE TEMP TABLE display_profiles (
                        id uuid PRIMARY KEY DEFAULT gen_random_uuid(), display_name text UNIQUE)
                    """)
                let changes = Changes<DisplayProfile>().setting(\.name, to: "One")
                let create = try changes.changeset().uniqueConstraint(\.name, name: "display_profiles_display_name_key")
                let first = try await repo.save(create)
                #expect(first.name == "One")
                let error = await #expect(throws: ValidationErrors.self) { try await repo.save(create) }
                #expect(error?["name"] == ["has already been taken"])
                let edit = try Changes<DisplayProfile>().changeset(for: first).prepareChanges { changeset, _ in
                    changeset.putChange(\.name, "Two")
                }
                #expect(try await repo.save(edit).name == "Two")
                let invalid = create.addError(\.name, message: "reserved")
                let invalidError = await #expect(throws: ValidationErrors.self) { try await repo.save(invalid) }
                #expect(invalidError?["name"] == ["reserved"])
            }
        } catch {
            await client.shutdown()
            throw error
        }
        await client.shutdown()
    }

    @Test("Fields are set and read by key path, in the order first set")
    func setAndRead() {
        var changes = Changes<Note>()
        #expect(changes.isEmpty)
        changes.set(\.title, to: "Draft")
        changes.set(\.body, to: nil)
        changes.set(\.title, to: "Final")

        #expect(changes.fields == ["title", "body"])
        #expect(changes[\.title] == "Final")
        #expect(changes.contains(\.body))
        #expect(changes[\.body] == .some(nil))
        #expect(!changes.contains(\.rating))
        #expect(changes[\.rating] == nil)
    }

    @Test("apply writes every change to a record")
    func apply() {
        var note = Note()
        note.rating = 2
        Changes<Note>().setting(\.title, to: "Plan").setting(\.body, to: "Notes").setting(\.pinned, to: true)
            .apply(to: &note)
        #expect(note.title == "Plan")
        #expect(note.body == "Notes")
        #expect(note.pinned)
        #expect(note.rating == 2)
    }

    @Test("trimmingWhitespace trims String and String? values")
    func trimming() {
        var note = Note()
        let changes = Changes<Note>()
            .setting(\.title, to: "  Plan \n")
            .setting(\.body, to: " text ")
            .setting(\.rating, to: 3)
            .trimmingWhitespace()
        changes.apply(to: &note)
        #expect(note.title == "Plan")
        #expect(note.body == "text")
        #expect(changes[\.body] == "text")
        #expect(note.rating == 3)
        #expect(Changes<Note>().setting(\.body, to: nil).trimmingWhitespace()[\.body] == .some(nil))
    }

    @Test("Writes set updatedAt unless the changes do")
    func touchesUpdatedAt() async throws {
        let metadata = await SchemaRegistry.shared.register(Note.self)
        let touched = try Changes<Note>().setting(\.title, to: "Plan").columnValues(touching: metadata)
        #expect(touched.map(\.field) == ["title", "updatedAt"])

        let date = Date(timeIntervalSince1970: 0)
        let explicit = try Changes<Note>().setting(\.updatedAt, to: date).columnValues(touching: metadata)
        #expect(explicit.map(\.field) == ["updatedAt"])
        #expect(explicit.first?.value as? Date == date)

        let archived = await SchemaRegistry.shared.register(ArchivedNote.self)
        #expect(try Changes<ArchivedNote>().setting(\.title, to: "Old").columnValues(touching: archived).map(\.field) == ["title"])
    }

    @Test("A property that isn't a column applies in memory but can't be written")
    func unmappedProperty() async throws {
        let changes = Changes<Note>().setting(\.shoutedTitle, to: "Loud")
        var note = Note()
        changes.apply(to: &note)
        #expect(note.title == "Loud")
        #expect(throws: SpectroError.self) { try changes.columnValues() }
        await #expect(throws: SpectroError.self) {
            try await RecordingRepo().update(Note.self, id: UUID(), changes)
        }
    }

    @Test("Repo.update sends Spectro the property names")
    func typedUpdate() async throws {
        let repo = RecordingRepo()
        _ = try await repo.update(Note.self, id: UUID(), Changes().setting(\.pinned, to: true))
        let sent = try #require(repo.updates.first)
        #expect(Set(sent.keys) == ["pinned", "updatedAt"])
        #expect(sent["pinned"] as? Bool == true)
    }

    @Test("Repo.update without changes doesn't touch updatedAt")
    func emptyUpdate() async throws {
        let repo = RecordingRepo()
        _ = try await repo.update(Note.self, id: UUID(), Changes())
        #expect(repo.updates.isEmpty)
    }
}

// MARK: - Permitted

@Suite("Permitted")
struct PermittedTests {

    @Test("Form values decode the permitted fields and ignore the rest")
    func formFields() throws {
        let changes = try FormValues([
            "title": "Plan", "body": "", "pinned": "on", "rating": "3", "ownerId": UUID().uuidString,
        ]).decode(Note.editable)
        #expect(changes.fields == ["title", "body", "pinned", "rating"])
        #expect(changes[\.title] == "Plan")
        #expect(changes[\.body] == .some(nil))
        #expect(changes[\.pinned] == true)
        #expect(changes[\.rating] == 3)
        #expect(!changes.contains(\.ownerId))
        #expect(Note.editable.names == ["title", "body", "pinned", "rating"])
    }

    @Test("An unchecked checkbox is false and a missing optional field is nil")
    func formDefaults() throws {
        let changes = try FormValues(["title": "Plan", "rating": "1"]).decode(Note.editable)
        #expect(changes[\.pinned] == false)
        #expect(changes[\.body] == .some(nil))
    }

    @Test func partialFormPreservesOmittedValuesAndAcceptsExplicitClears() throws {
        var note = Note()
        note.title = "Original"
        note.pinned = true
        note.body = "Keep me"
        let form = TestConnection.build(method: .post)
            .assign(BodyParamsKey.self, value: ["rating": "5", "ownerId": UUID().uuidString])
        let edits = try form.permit(Note.editable.partial)
        #expect(edits.fields == ["rating"])
        #expect(try edits.changeset(for: note).validateRequired(\.title).isValid)
        edits.apply(to: &note)
        #expect(note.rating == 5 && note.pinned && note.body == "Keep me")

        let clear = try FormValues(["pinned": "false", "body": ""]).decode(Note.editable.partial)
        #expect(clear[\.body] == .some(nil))
        clear.apply(to: &note)
        #expect(!note.pinned && note.body == nil)
        #expect(throws: ValidationErrors.self) { try FormValues(["rating": "many"]).decode(Note.editable.partial) }
    }

    @Test func partialJSONStillValidatesSubmittedValuesAndMapsAliases() throws {
        let fields = Permitted<Reminder>(\.remindAt, \.contactID).partial
        let changes = try TestConnection.buildJSON(json: #"{"remind_at":null,"id":"ignored"}"#).permit(fields)
        #expect(changes.fields == ["remindAt"])
        #expect(changes[\.remindAt] == .some(nil))
        #expect(try TestConnection.buildJSON(json: "{}").permit(fields).isEmpty)
        let errors = try #require(throws: ValidationErrors.self) {
            try TestConnection.buildJSON(json: #"{"remind_at":5,"contact_id":null}"#).permit(fields)
        }
        #expect(errors.fieldErrors == ["remindAt": ["is invalid"], "contactID": ["can't be blank"]])
    }

    @Test func omittedDefaultsSurviveDecoding() throws {
        let fields = Permitted<DraftMonitor>(\.kind, \.enabled)
        let input = try FormValues([:]).decode(fields)
        #expect(!input.contains(\.kind))
        #expect(input.contains(\.enabled))
        let instance = try input.changeset().applyToInstance()
        #expect(instance.kind == "http")
        #expect(!instance.enabled)
        let json = TestConnection.build(method: .post, path: "/", body: .buffered(Data("{}".utf8)),
                                        headers: [.contentType: "application/json"])
        let changes = try json.permit(fields)
        #expect(!changes.contains(\.kind))
        #expect(!changes.contains(\.enabled))
    }

    @Test("Every missing or invalid form field is reported")
    func formErrors() {
        #expect {
            try FormValues(["rating": "many"]).decode(Note.editable)
        } throws: { error in
            let errors = error as? ValidationErrors
            return errors?["title"] == ["can't be blank"] && errors?["rating"] == ["is invalid"]
        }
    }

    @Test("A form field named by key path has the permitted name, the submitted value, and its errors")
    func keyPathFields() throws {
        let values = ["title": "Plan", "rating": "many"]
        let errors = try #require(throws: ValidationErrors.self) { try FormValues(values).decode(Note.editable) }
        let form = FormValues(values, errors: errors)
        #expect(form[\Note.title] == form["title"])
        #expect(form[\Note.title].value == "Plan")
        #expect(form[\Note.rating].name == "rating")
        #expect(form[\Note.rating].errors == ["is invalid"])
        #expect(form[\Note.updatedAt].name == "updatedAt")
        // A property that isn't a column has the name Permitted gives it.
        #expect(form[\Note.shoutedTitle].name == Changes<Note>.name(of: \Note.shoutedTitle))
    }

    @Test("A record's permitted fields fill a form that decodes back to the record")
    func formFromRecord() throws {
        var gadget = Gadget()
        gadget.name = "Lamp \"Pro\" / 2"
        gadget.note = nil
        gadget.active = true
        gadget.count = 3
        gadget.price = 12.5
        gadget.releasedAt = Date(timeIntervalSince1970: 1_767_225_600)
        gadget.serial = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        gadget.tags = ["desk", "light"]
        gadget.blob = Data("Hi".utf8)

        let form = FormValues(gadget, Gadget.editable)
        #expect(form.values == [
            "name": "Lamp \"Pro\" / 2", "note": "", "active": "true", "count": "3", "price": "12.5",
            "releasedAt": "2026-01-01T00:00:00Z", "serial": "00000000-0000-0000-0000-000000000001",
            "tags": #"["desk","light"]"#, "blob": "SGk=",
        ])
        #expect(form[\Gadget.name].value == gadget.name)

        let changes = try form.decode(Gadget.editable)
        var decoded = Gadget()
        changes.apply(to: &decoded)
        #expect(decoded.name == gadget.name)
        #expect(decoded.note == nil)
        #expect(decoded.active && decoded.count == 3 && decoded.price == 12.5)
        #expect(decoded.releasedAt == gadget.releasedAt)
        #expect(decoded.serial == gadget.serial)
        #expect(decoded.tags == gadget.tags)
        #expect(decoded.blob == gadget.blob)
    }

    @Test("A form filled from a record keeps the errors it is given, and leaves out fields it doesn't permit")
    func formFromRecordWithErrors() {
        var note = Note()
        note.title = "Plan"
        note.body = "Soon"
        var errors = ValidationErrors()
        errors.add(field: "title", "is taken")
        let form = FormValues(note, Note.editable, errors: errors)
        #expect(form.values == ["title": "Plan", "body": "Soon", "pinned": "false", "rating": "0"])
        #expect(form[\Note.title].errors == ["is taken"])
        #expect(form.values["ownerId"] == nil)
    }

    @Test func jsonRoundTripsAnExplicitColumnName() throws {
        var record = DisplayProfile()
        record.name = "Ada"
        let body = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        let permitted = Permitted<DisplayProfile>(\.name)
        let changes = try TestConnection.buildJSON(json: body).permit(permitted)
        #expect(changes[\.name] == "Ada")
    }

    @Test func formPreservesFractionalSeconds() throws {
        for seconds in [1_767_225_600.375, 1_767_225_600.123456, -0.75] {
            var gadget = Gadget()
            gadget.releasedAt = Date(timeIntervalSince1970: seconds)
            let permitted = Permitted<Gadget>(\.releasedAt)
            let changes = try FormValues(gadget, permitted).decode(permitted)
            #expect(changes[\.releasedAt] == gadget.releasedAt)
        }
    }

    @Test("conn.permit reads query, form, and path parameters")
    func connectionForm() throws {
        let conn = TestConnection.build(method: .post, path: "/notes?title=Query&rating=1")
            .assign(BodyParamsKey.self, value: ["title": "Form", "pinned": "true"])
        let changes = try conn.permit(Note.editable)
        #expect(changes[\.title] == "Form")
        #expect(changes[\.rating] == 1)
        #expect(changes[\.pinned] == true)
    }

    @Test("conn.permit decodes JSON bodies; a missing optional is left unchanged and null clears it")
    func connectionJSON() throws {
        let conn = TestConnection.buildJSON(json: #"{"title": "Plan", "pinned": true, "rating": 4, "ownerId": "x"}"#)
        let changes = try conn.permit(Note.editable)
        #expect(changes[\.title] == "Plan")
        #expect(!changes.contains(\.body))
        #expect(changes[\.pinned] == true)
        #expect(changes[\.rating] == 4)
        #expect(!changes.contains(\.ownerId))

        let cleared = try TestConnection.buildJSON(json: #"{"title": "Plan", "body": null, "pinned": true, "rating": 4}"#)
            .permit(Note.editable)
        #expect(cleared.contains(\.body))
        #expect(cleared[\.body] == .some(nil))
    }

    @Test("A JSON body may name fields as @Schema encodes them, or in the usual snake_case")
    func connectionJSONSnakeCase() throws {
        let permitted = Permitted<Reminder>(\.remindAt, \.contactID)
        let encoded = try TestConnection.buildJSON(json: #"{"remind_at": "noon", "contact_i_d": "a"}"#).permit(permitted)
        #expect(encoded[\.remindAt] == "noon")
        #expect(encoded[\.contactID] == "a")

        let usual = try TestConnection.buildJSON(json: #"{"remindAt": "dawn", "contact_id": "b"}"#).permit(permitted)
        #expect(usual[\.remindAt] == "dawn")
        #expect(usual[\.contactID] == "b")

        #expect {
            try TestConnection.buildJSON(json: #"{"remind_at": "noon"}"#).permit(permitted)
        } throws: { error in
            (error as? ValidationErrors)?["contactID"] == ["can't be blank"]
        }
        // An invalid value is named after the property too, not the spelling the body used.
        #expect {
            try TestConnection.buildJSON(json: #"{"remind_at": 5, "contact_id": 7}"#).permit(permitted)
        } throws: { error in
            (error as? ValidationErrors)?.fieldErrors == ["remindAt": ["is invalid"], "contactID": ["is invalid"]]
        }
    }

    @Test("JSON errors name every field; a body that isn't an object is a bad request")
    func connectionJSONErrors() {
        #expect {
            try TestConnection.buildJSON(json: #"{"title": 5, "body": null, "rating": "x"}"#).permit(Note.editable)
        } throws: { error in
            let errors = error as? ValidationErrors
            return errors?["title"] == ["is invalid"] && errors?["pinned"] == ["can't be blank"]
                && errors?["rating"] == ["is invalid"] && errors?["body"] == []
        }
        #expect {
            try TestConnection.buildJSON(json: "[1]").permit(Note.editable)
        } throws: { error in
            (error as? NexusHTTPError)?.status == .badRequest
        }
    }
}

// MARK: - Validation

@Suite("Changes validation")
struct ChangesValidationTests {

    private let rules: [ValidatorRule<Changes<Note>>] = [
        .required(\.title),
        .length(\.title, max: 5),
        .length(\.body, max: 3),
        .number(\.rating, lessThanOrEqual: 5),
        .custom(\.rating) { $0 == 0 ? "can't be zero" : nil },
    ]

    @Test("Rules name each field after the schema property")
    func fieldNames() async {
        let changes = Changes<Note>().setting(\.title, to: "Too long").setting(\.body, to: "Long").setting(\.rating, to: 0)
        await #expect {
            try await changes.validated(using: rules)
        } throws: { error in
            let errors = error as? ValidationErrors
            return errors?["title"] == ["should be at most 5 characters"]
                && errors?["body"] == ["should be at most 3 characters"]
                && errors?["rating"] == ["can't be zero"]
        }
    }

    @Test("Rules skip fields the changes don't set, except required")
    func absentFields() async throws {
        let partial = Changes<Note>().setting(\.pinned, to: true)
        await #expect {
            try await partial.validated(using: rules)
        } throws: { error in
            (error as? ValidationErrors)?.fieldErrors == ["title": ["can't be blank"]]
        }
        let valid = try await partial.validated(using: [.length(\.title, max: 5), .number(\.rating, lessThan: 2)])
        #expect(valid[\.pinned] == true)
    }

    @Test("A nil optional passes its rules unless required")
    func optionalFields() async throws {
        let empty = Changes<Note>().setting(\.body, to: nil)
        _ = try await empty.validated(using: [
            .length(\.body, min: 2), .format(\.body, pattern: "^x"), .email(\.body), .url(\.body),
            .inclusion(\.body, in: ["a", "b"]), .exclusion(\.body, from: ["a"]),
        ])
        await #expect(throws: ValidationErrors.self) { try await empty.validated(using: [.required(\.body)]) }

        let set = Changes<Note>().setting(\.body, to: "c")
        await #expect {
            try await set.validated(using: [.inclusion(\.body, in: ["a", "b"]), .custom(\.body) { $0 == "c" ? "is c" : nil }])
        } throws: { error in
            (error as? ValidationErrors)?["body"] == ["is not included in the list", "is c"]
        }
    }

    @Test("A blank string gets only required's error, and passes the other rules")
    func blankFields() async throws {
        let blank = Changes<Note>().setting(\.title, to: "  ").setting(\.body, to: "")
        let formats: [ValidatorRule<Changes<Note>>] = [
            .length(\.title, min: 2), .url(\.title), .email(\.title), .format(\.title, pattern: "^x"),
            .inclusion(\.title, in: ["a"]), .custom(\.title) { _ in "is wrong" },
            .url(\.body), .length(\.body, min: 2), .custom(\.body) { _ in "is wrong" },
        ]
        await #expect {
            try await blank.validated(using: [.required(\.title)] + formats)
        } throws: { error in
            (error as? ValidationErrors)?.fieldErrors == ["title": ["can't be blank"]]
        }
        _ = try await blank.validated(using: formats)
    }
}

// MARK: - ScopedRepo

@Suite("ScopedRepo")
struct ScopedRepoTests {

    let owner = UUID()
    let id = UUID()

    @Test("update matches the primary key and the owner in one statement")
    func updateStatement() async throws {
        let repo = RecordingRepo()
        let notes = repo.scoped(\Note.ownerId, to: owner)
        await #expect(performing: {
            try await notes.update(id, Changes().setting(\.title, to: "Plan").setting(\.ownerId, to: UUID()))
        }, throws: isNotFound)

        let statement = try #require(repo.statements.first)
        #expect(statement.sql == #"UPDATE "notes" SET "title" = $1, "updated_at" = $2 WHERE "id" = $3 AND "owner_id" = $4 RETURNING *"#)
        #expect(statement.parameters.count == 4)
        #expect(statement.parameters[0].string == "Plan")
        #expect(statement.parameters[2].uuid == id)
        #expect(statement.parameters[3].uuid == owner)
    }

    @Test("update without changes, or changing only the owner, reads the record without writing")
    func updateWithoutChanges() async throws {
        var note = Note()
        note.ownerId = owner
        let repo = RecordingRepo(stored: note)
        let notes = repo.scoped(\Note.ownerId, to: owner)
        _ = try await notes.update(id, Changes())
        _ = try await notes.update(id, Changes().setting(\.ownerId, to: UUID()))
        #expect(repo.statements.isEmpty)
    }

    @Test("delete matches the primary key and the owner, and soft deletes when the schema does")
    func deleteStatements() async throws {
        let repo = RecordingRepo()
        await #expect(performing: { try await repo.scoped(\Note.ownerId, to: owner).delete(id) }, throws: isNotFound)
        await #expect(performing: { try await repo.scoped(\ArchivedNote.ownerId, to: owner).delete(id) }, throws: isNotFound)
        await #expect(performing: {
            try await repo.scoped(\ArchivedNote.ownerId, to: owner).update(id, Changes().setting(\.title, to: "Old"))
        }, throws: isNotFound)

        #expect(repo.statements.map(\.sql) == [
            #"DELETE FROM "notes" WHERE "id" = $1 AND "owner_id" = $2 RETURNING "id""#,
            #"UPDATE "archived_notes" SET "deleted_at" = NOW() WHERE "id" = $1 AND "owner_id" = $2 AND "deleted_at" IS NULL RETURNING "id""#,
            #"UPDATE "archived_notes" SET "title" = $1 WHERE "id" = $2 AND "owner_id" = $3 AND "deleted_at" IS NULL RETURNING *"#,
        ])
        #expect(repo.statements[0].parameters.map(\.uuid) == [id, owner])
    }

    @Test("get returns only the owner's record")
    func get() async throws {
        var note = Note()
        note.ownerId = owner
        note.title = "Mine"
        #expect(try await RecordingRepo(stored: note).scoped(\Note.ownerId, to: owner).get(id).title == "Mine")
        await #expect(performing: { try await RecordingRepo(stored: note).scoped(\Note.ownerId, to: UUID()).get(id) },
                      throws: isNotFound)
        await #expect(performing: { try await RecordingRepo().scoped(\Note.ownerId, to: owner).get(id) },
                      throws: isNotFound)
    }

    @Test("insert assigns the owner, whatever the changes say")
    func insert() async throws {
        let repo = RecordingRepo()
        let created = try await repo.scoped(\Note.ownerId, to: owner)
            .insert(Changes().setting(\.title, to: "Plan").setting(\.ownerId, to: UUID()))
        #expect(created.ownerId == owner)
        #expect(created.title == "Plan")
        #expect((repo.inserted.first as? Note)?.ownerId == owner)
    }
}
