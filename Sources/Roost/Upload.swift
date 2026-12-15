import Foundation
import Nexus

/// A file a browser sent with a form, as ``Nexus/Connection/upload(_:)`` returns it.
///
/// The whole file is in memory, as ``data``: ``browserPlugs(maxBodySize:maxBodySizes:except:)`` and
/// ``RoostApp/maxRequestBodySize`` decide how large it may be.
public struct Upload: Sendable, Equatable {
    /// The file's name on the user's machine, without its folders and control
    /// characters. It may be empty. Never use it as a path: store the data under
    /// a name of your own, such as a UUID.
    public let filename: String
    /// The media type the browser sent, usually from the file's extension, or
    /// `application/octet-stream` when it sent none. Check the data before you
    /// trust it.
    public let contentType: String
    public let data: Data

    public init(filename: String, contentType: String = "application/octet-stream", data: Data) {
        self.filename = filename
        self.contentType = contentType
        self.data = data
    }
}

extension Connection {
    /// The file the form's `name` field sent, or `nil` when there is none, as
    /// when the user chose no file. Reads what `bodyParser()` parsed, which
    /// ``browserPlugs(maxBodySize:maxBodySizes:except:)`` includes.
    ///
    /// ```swift
    /// guard let avatar = conn.upload("avatar") else { throw NexusHTTPError(.unprocessableContent) }
    /// try avatar.data.write(to: uploads.appending(path: UUID().uuidString))
    /// ```
    ///
    /// A field takes one file: for a `multiple` input, the last one.
    public func upload(_ name: String) -> Upload? {
        // A file input left empty still sends a part, with no filename and no data.
        guard let file = uploadedFile(name), !(file.filename.isEmpty && file.data.isEmpty) else { return nil }
        // Some browsers send the file's whole path.
        let base = file.filename.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let filename = String(String.UnicodeScalarView(base.unicodeScalars.filter { $0.properties.generalCategory != .control }))
        let contentType = file.contentType.flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
        return Upload(filename: filename, contentType: contentType, data: file.data)
    }
}
