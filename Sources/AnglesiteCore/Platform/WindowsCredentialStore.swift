#if os(Windows)
import Foundation
import WinSDK

/// Stores secrets in Windows Credential Manager, for this user on this computer.
///
/// Windows never asks the user before it gives a secret to a program, so ``withoutUserInteraction``
/// is the store itself. As with each store of this kind on Windows, every program that the user
/// starts can read the entries.
///
/// An entry holds at most 2,560 bytes, and a sign-in to Bluesky can be longer. A longer value is in
/// more than one entry: the account's own entry has the first part and names the others.
public struct WindowsCredentialStore: SecretStore {
    /// A call to Windows that failed.
    public struct Failure: Error, Equatable {
        /// The function that failed.
        public let call: String
        /// What `GetLastError` gave.
        public let code: UInt32
    }

    /// An entry that doesn't hold the text that the store wrote.
    public struct Unreadable: Error {}

    /// The name before each entry's own, which keeps this store's entries apart from others. The
    /// user sees it in Credential Manager.
    public let service: String

    /// Creates a store for `service`.
    ///
    /// - Parameter service: The app's identifier. A test uses one of its own.
    public init(service: String = "io.dwk.anglesite") {
        self.service = service
    }

    /// Writes change more than one entry, so only one operation runs at a time.
    private static let lock = NSLock()

    public func read(account: String) throws -> String? {
        try Self.lock.withLock {
            let name = name(of: account)
            guard let first = try Self.entry(name) else { return nil }
            var data = first.value
            for part in Self.parts(first.more, of: name) {
                guard let next = try Self.entry(part) else { throw Unreadable() }
                data += next.value
            }
            guard let text = String(data: data, encoding: .utf8) else { throw Unreadable() }
            return text
        }
    }

    public func write(_ value: String, account: String) throws {
        if value.isEmpty { return try delete(account: account) }
        try Self.lock.withLock {
            let name = name(of: account)
            let old = try Self.entry(name)?.more ?? ""
            let data = Data(value.utf8), size = Int(CRED_MAX_CREDENTIAL_BLOB_SIZE)
            let count = (data.count - 1) / size
            // New names for the other parts, so that the old value stays whole until the last step.
            let more = count == 0 ? "" : "\(UUID().uuidString) \(count)"
            do {
                for (index, part) in Self.parts(more, of: name).enumerated() {
                    try Self.set(part, to: data.dropFirst((index + 1) * size).prefix(size), more: "")
                }
                try Self.set(name, to: data.prefix(size), more: more)
            } catch {
                for part in Self.parts(more, of: name) { try? Self.remove(part) }
                throw error
            }
            // The new value is there, so a part of the old one that stays is no failed write.
            for part in Self.parts(old, of: name) { try? Self.remove(part) }
        }
    }

    public func delete(account: String) throws {
        try Self.lock.withLock {
            let name = name(of: account)
            guard let old = try Self.entry(name)?.more else { return }
            // The account's own entry goes last, because only it has the names of the others: after a
            // failure, another call can then finish the work.
            for part in Self.parts(old, of: name) { try Self.remove(part) }
            try Self.remove(name)
        }
    }

    /// The name of the account's own entry. Windows takes `A` and `a` in a name for the same, so a
    /// capital letter gets a `^` before it: two feeds can differ in that only.
    private func name(of account: String) -> String {
        var name = "\(service):"
        for scalar in account.unicodeScalars {
            if scalar == "^" || scalar.properties.changesWhenLowercased { name += "^" }
            name.unicodeScalars.append(scalar)
        }
        return name
    }

    /// The names of the entries with the rest of a long value.
    private static func parts(_ more: String, of name: String) -> [String] {
        let words = more.split(separator: " ")
        guard words.count == 2, let count = Int(words[1]), count > 0 else { return [] }
        return (1...count).map { "\(name) \(words[0]) \($0)" }
    }

    // MARK: Windows

    private static func entry(_ name: String) throws -> (value: Data, more: String)? {
        var found: PCREDENTIALW?
        let read = name.withCString(encodedAs: UTF16.self) { CredReadW($0, DWORD(CRED_TYPE_GENERIC), 0, &found) }
        guard read, let found else {
            let code = GetLastError()
            if code == DWORD(ERROR_NOT_FOUND) { return nil }
            throw Failure(call: "CredReadW", code: code)
        }
        defer { CredFree(found) }
        let entry = found.pointee
        let value = entry.CredentialBlob.map { Data(bytes: $0, count: Int(entry.CredentialBlobSize)) } ?? Data()
        return (value, entry.Comment.map { String(decodingCString: $0, as: UTF16.self) } ?? "")
    }

    private static func set(_ name: String, to value: Data, more: String) throws {
        var name = Array(name.utf16) + [0], more = Array(more.utf16) + [0], value = Array(value)
        let size = DWORD(value.count)
        let written = name.withUnsafeMutableBufferPointer { name in
            more.withUnsafeMutableBufferPointer { more in
                value.withUnsafeMutableBufferPointer { value in
                    var entry = CREDENTIALW()
                    entry.Type = DWORD(CRED_TYPE_GENERIC)
                    // For this computer only: Windows would copy the other kind to a work network.
                    entry.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                    entry.TargetName = name.baseAddress
                    entry.Comment = more.baseAddress
                    entry.CredentialBlob = value.baseAddress
                    entry.CredentialBlobSize = size
                    return CredWriteW(&entry, 0)
                }
            }
        }
        if !written { throw Failure(call: "CredWriteW", code: GetLastError()) }
    }

    private static func remove(_ name: String) throws {
        let removed = name.withCString(encodedAs: UTF16.self) { CredDeleteW($0, DWORD(CRED_TYPE_GENERIC), 0) }
        if removed { return }
        let code = GetLastError()
        if code != DWORD(ERROR_NOT_FOUND) { throw Failure(call: "CredDeleteW", code: code) }
    }
}
#endif
