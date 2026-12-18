import Foundation

/// Material import (`projects.materials`, b-editor/beutl #48): import a file uploaded through `files` into a project's
/// `resources/materials` folder so it can be attached to an agent instruction.
enum RemoteMaterialMethods {
    static let capability = "projects.materials"
    static let importMaterial = "materials/import"
}

/// Starting and following a project export from the phone (`exports`, b-editor/beutl #49).
enum RemoteExportMethods {
    static let capability = "exports"
    static let start = "exports/start"
    static let status = "exports/status"
    static let cancel = "exports/cancel"
    static let changed = "exports/changed"
}
