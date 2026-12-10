import Roost

@ESWTemplate("index.live.hesw")
struct BookmarksLiveView {
    let bookmarks: [Bookmark]
    var filter: ReadingFilter = .unread

    var visible: [Bookmark] { bookmarks.filter { filter.includes($0) } }
}
