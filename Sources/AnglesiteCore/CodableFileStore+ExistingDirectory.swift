import Foundation

extension CodableFileStore {
    /// Like ``save(_:)``, but throws instead of creating the file's directory when it is missing.
    ///
    /// For files in a site package's `Config/` that were written with a plain atomic
    /// `Data.write` before #2541, which threw when `Config/` was gone. Their callers mostly
    /// save best-effort (`try?`) after an async step; if the owner moved or trashed the package
    /// meanwhile, recreating the directory would leave a stray `….anglesite/Config/` at the old
    /// path. Keeping the throw keeps that case a quiet no-op, as it was.
    func saveIntoExistingDirectory(_ value: Value, fileManager: FileManager = .default) throws {
        let directory = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: directory.path])
        }
        try save(value)
    }
}
