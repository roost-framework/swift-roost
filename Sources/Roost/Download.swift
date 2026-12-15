import Foundation
import HTTPTypes
import Nexus

/// Whether a browser saves a response as a file or shows it in the page.
public enum ContentDisposition: String, Sendable {
    /// The browser saves the response under the given filename.
    case attachment
    /// The browser shows the response if it can, and uses the filename when saving it.
    case inline
}

extension Connection {
    /// Returns a halted connection that sends `data` as a file to download, as
    /// Phoenix's `send_download/3` does.
    ///
    /// The filename may contain any character: `Content-Disposition` carries an
    /// ASCII fallback in `filename` and the UTF-8 name in `filename*` (RFC 6266).
    ///
    /// ```swift
    /// return conn.sendDownload(Data(report.utf8), filename: "Incident #42 — post-mortem.md")
    /// ```
    ///
    /// - Parameters:
    ///   - data: The file's content.
    ///   - filename: The name the browser saves the file under.
    ///   - contentType: The MIME type. When `nil`, it comes from the filename's
    ///     extension, or is `application/octet-stream`.
    ///   - disposition: `.attachment` to save the file, `.inline` to show it.
    ///   - status: The HTTP status. Defaults to `.ok`.
    public func sendDownload(
        _ data: Data,
        filename: String,
        contentType: String? = nil,
        disposition: ContentDisposition = .attachment,
        status: HTTPResponse.Status = .ok
    ) -> Connection {
        var copy = roost_downloadHeaders(filename: filename, contentType: contentType, disposition: disposition)
        copy.response.status = status
        copy.responseBody = .buffered(data)
        copy.isHalted = true
        return copy
    }

    /// Returns a halted connection that streams a file to download, for content
    /// too large to hold in memory. `producer` runs as in `sendChunked`.
    ///
    /// ```swift
    /// return conn.sendDownload(filename: "audit.csv") { writer in
    ///     for try await page in events.pages(of: 500) {
    ///         try await writer.write(page.csvLines())
    ///     }
    /// }
    /// ```
    public func sendDownload(
        filename: String,
        contentType: String? = nil,
        disposition: ContentDisposition = .attachment,
        status: HTTPResponse.Status = .ok,
        producer: @escaping @Sendable (inout any ChunkWriter) async throws -> Void
    ) -> Connection {
        roost_downloadHeaders(filename: filename, contentType: contentType, disposition: disposition)
            .sendChunked(status: status, handler: producer)
    }

    /// Returns a halted connection that streams the file at `path` to download.
    ///
    /// As with `sendFile(path:)`, validate a path that comes from the request
    /// before calling this.
    ///
    /// - Parameters:
    ///   - path: The absolute path of the file to send.
    ///   - filename: The name the browser saves the file under. Defaults to the
    ///     last component of `path`.
    ///   - contentType: The MIME type. When `nil`, it comes from the filename's
    ///     extension, or is `application/octet-stream`.
    ///   - disposition: `.attachment` to save the file, `.inline` to show it.
    /// - Throws: A 404 if there is no file at `path`.
    public func sendDownload(
        file path: String,
        filename: String? = nil,
        contentType: String? = nil,
        disposition: ContentDisposition = .attachment
    ) throws -> Connection {
        let name = filename ?? (path as NSString).lastPathComponent
        let type = contentType ?? roost_downloadContentType(for: name)
        return try sendFile(path: path, contentType: type)
            .roost_downloadHeaders(filename: name, contentType: type, disposition: disposition)
    }

    private func roost_downloadHeaders(
        filename: String, contentType: String?, disposition: ContentDisposition
    ) -> Connection {
        var copy = self
        copy.response.headerFields[.contentType] = contentType ?? roost_downloadContentType(for: filename)
        copy.response.headerFields[.contentDisposition] = roost_contentDisposition(disposition, filename: filename)
        return copy
    }
}

/// `attachment; filename="report.csv"`, plus `filename*=UTF-8''…` when the name
/// isn't plain ASCII. The fallback replaces each character it can't quote with `_`.
func roost_contentDisposition(_ disposition: ContentDisposition, filename: String) -> String {
    let quotable: (Unicode.Scalar) -> Bool = { $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F && $0 != "\"" && $0 != "\\" }
    if filename.unicodeScalars.allSatisfy(quotable) {
        return "\(disposition.rawValue); filename=\"\(filename)\""
    }
    let fallback = String(String.UnicodeScalarView(filename.unicodeScalars.map { quotable($0) ? $0 : "_" }))
    // RFC 8187 attr-char: ALPHA / DIGIT / "!#$&+-.^_`|~"
    let attrChar = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$&+-.^_`|~")
    let encoded = filename.addingPercentEncoding(withAllowedCharacters: attrChar) ?? fallback
    return "\(disposition.rawValue); filename=\"\(fallback)\"; filename*=UTF-8''\(encoded)"
}

private func roost_downloadContentType(for filename: String) -> String {
    switch (filename as NSString).pathExtension.lowercased() {
    case "csv": "text/csv; charset=utf-8"
    case "txt": "text/plain; charset=utf-8"
    case "md", "markdown": "text/markdown; charset=utf-8"
    case "html", "htm": "text/html; charset=utf-8"
    case "json": "application/json"
    case "xml": "application/xml"
    case "pdf": "application/pdf"
    case "zip": "application/zip"
    case "gz": "application/gzip"
    case "ics": "text/calendar; charset=utf-8"
    case "png": "image/png"
    case "jpg", "jpeg": "image/jpeg"
    case "gif": "image/gif"
    case "svg": "image/svg+xml"
    case "webp": "image/webp"
    case "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    default: "application/octet-stream"
    }
}
