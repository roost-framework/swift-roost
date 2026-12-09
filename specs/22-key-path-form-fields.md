# Spec: Form fields named by key path

**Status:** Approved
**Date:** 2026-12-09
**Depends on:** nothing

---

## 1. Goal

`Permitted<Model>` and `Changes<Model>` name fields by key path, but a form
names them by string: `form["title"]`
(`examples/Roost/Sources/RoostExample/Views/bookmarks/form.esw`). A misspelled
or renamed field compiles and shows an empty input.

## 2. Why it is cheap

A form field's name, a permitted name and a validation error's key are the
same string by construction: the Swift property's name, which
`Changes<Model>.name(of:)` returns (`Sources/Roost/Data/Permitted.swift`).
`_keyPathToColumn`, despite its name, holds property names. So the subscript
only has to ask the same function.

## 3. API

```swift
extension FormValues {
    /// The field `Permitted` and validation errors name with the same key path.
    public subscript<Model: Schema, Value>(_ field: KeyPath<Model, Value>) -> FormInput { get }
}
```

```html
<.input field={form[\Bookmark.title]} label="Title" />
```

The template names the model, because nothing there can infer it. For a key
path that is not a stored column, the subscript does what `Permitted` does for
the same key path. `FormValues` does not become generic: that would break 2.x.

## 4. Files

- `Sources/Roost/Validations/FormValues.swift`: the subscript.
- `Tests/RoostTests`: the field's name equals the permitted name, a submitted
  value appears, and an error attaches.
- `examples/Roost/Sources/RoostExample/Views/bookmarks/form.esw`: use it, if
  ESW passes `\` through inside `{...}`. Build the example to find out. If it
  doesn't, leave the example as it is and say so in the report.
- `Sources/Roost/Roost.docc/ViewsAndForms.md`: show it beside the string form.
- `CHANGELOG.md`: a line under Unreleased.

## 5. Out of scope

Moving the forms roost-cli generates to `<.input>`.

## 6. Done when

`swift build` prints no warnings, `swift test` passes, the example builds, and
`python3 scripts/build_docs.py` passes.
