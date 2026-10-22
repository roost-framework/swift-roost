import Roost

@ESWTemplate("show.esw")
struct BookmarkShowView: TitledView {
    let bookmark: Bookmark
    var title: String { bookmark.title }

    var status: String {
        guard bookmark.read else { return "Saved for later" }
        guard let readAt = bookmark.readAt else { return "Finished reading" }
        return "Finished \(readAt.formatted(date: .abbreviated, time: .omitted))"
    }
}
