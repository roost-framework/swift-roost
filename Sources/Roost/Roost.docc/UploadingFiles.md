# Uploading files

Accept a file from a form, keep it, and test it.

## Overview

A form with a file input sends the file with its other fields. ``Input``
renders one with `type="file"`, and `<.form>` sends `multipart/form-data` as
soon as its content holds a file input:

```html
<.form action="/account/avatar" method="post">
  <.input field={form["avatar"]} label="Picture" type="file" attributes={["accept": "image/png, image/jpeg"]} />
  <button type="submit">Upload</button>
</.form>
```

``Nexus/Connection/upload(_:)`` returns the field's ``Upload``, or `nil` when
the user chose no file. The other fields are in `conn.bodyParams`, and the
form's CSRF token and `_method` work as in any form:

```swift
POST("/account/avatar") { conn in
    guard let avatar = conn.upload("avatar") else {
        return conn.putFlash(.error, "Choose a picture.").redirect(to: "/account")
    }
    let extensions = ["image/png": "png", "image/jpeg": "jpg"]
    guard let ext = extensions[avatar.contentType] else {
        throw NexusHTTPError(.unprocessableContent, message: "PNG or JPEG only")
    }
    let name = "\(UUID().uuidString).\(ext)"
    try avatar.data.write(to: URL(filePath: "Uploads").appending(path: name))
    return conn.putFlash(.info, "Picture saved.").redirect(to: "/account")
}
```

### Set the size limit

``browserPlugs(maxBodySize:maxBodySizes:except:)`` accepts bodies up to 1 MiB and
answers 413 above. Give the routes that take uploads a larger limit by path
prefix, and raise ``RoostApp/maxRequestBodySize``, 4 MiB by default, to the
largest of them:

```swift
var plugs: [Plug] {
    [requestId(), roost_requestLogger(), roost_staticFiles()] + browserPlugs(maxBodySizes: ["/account/avatar": 10 << 20])
}
var maxRequestBodySize: Int { 10 << 20 }
```

The server reads the whole body into memory before it routes the request, up
to ``RoostApp/maxRequestBodySize``, so every request may take that much: raise
it only as far as your largest upload.

### Keep the file

``Upload/filename`` is the name on the user's machine, without its folders.
Show it, but never build a path from it: store the data under a name of your
own, such as a UUID, and keep the original name in the database if you need
it. ``Upload/contentType`` is what the browser claims, usually from the
file's extension, so check the data before you serve it back as that type.

Files written to the server's disk disappear with a container that restarts
or moves. In production, write them to a volume or to object storage such as
S3, with a client package of your choice: Roost has no storage adapter.

### Test an upload

`TestApp` and `TestBrowser` post a multipart form with
`post(_:form:files:headers:)`:

```swift
let browser = app.browser()
let token = ...   // the CSRF token of a page the browser fetched, as for any form
let avatar = Upload(filename: "ada.png", contentType: "image/png", data: png)
let response = try await browser.post("/account/avatar", form: ["_csrf_token": token], files: ["avatar": avatar])
#expect(response.status == .seeOther)
```

`TestApp` applies ``RoostApp/maxRequestBodySize`` as the server does, so a
test of a body over it gets the 413.

### Know the limits

- A file is held in memory as ``Upload/data``, never streamed to disk.
- A field takes one file: a `multiple` input sends several, and the last one
  wins.
- A live page doesn't take files. Upload through a regular form, then update
  the page with a broadcast.
