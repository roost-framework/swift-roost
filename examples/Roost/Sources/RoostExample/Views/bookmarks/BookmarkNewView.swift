import Roost

@ESWTemplate("new.esw")
struct BookmarkNewView: TitledView {
    var values: [String: String] = [:]
    var errors = ValidationErrors()
    var title: String { "Save a link" }
}
