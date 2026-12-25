#if os(Windows)
import Foundation
import Synchronization
import WinSDK

/// The part of `Foundation.Process` that `InProcessBackend` uses, started the way the supervisor
/// needs it on Windows (#568). Foundation's own class starts each child with every inheritable
/// handle of the app and calls it ended only when all of its descendants have, and its
/// `terminate()` stops the child alone. This one:
///
/// - gives the child its three standard streams and no other handle, so that a child never keeps a
///   file open that the app wants to replace,
/// - puts the child in a job, so that `terminate()` stops its descendants too,
/// - ends with the child itself, not with its descendants,
/// - keeps empty arguments.
final class WindowsProcess: @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible {
        let call: String
        let code: DWORD
        var description: String { "\(call) failed (Windows error \(code))" }
    }

    var executableURL: URL?
    var arguments: [String]?
    var environment: [String: String]?
    var currentDirectoryURL: URL?
    var standardInput: Any?
    var standardOutput: Any?
    var standardError: Any?

    private struct State {
        var exitCode: Int32?
        var handler: (@Sendable (WindowsProcess) -> Void)?
        var pid: Int32 = 0
    }

    private let state = Mutex(State())
    private var process: HANDLE?
    private var job: HANDLE?
    private let exited = DispatchSemaphore(value: 0)

    deinit {
        if let process { CloseHandle(process) }
        if let job { CloseHandle(job) }
    }

    var processIdentifier: Int32 { state.withLock { $0.pid } }
    var isRunning: Bool { state.withLock { $0.pid != 0 && $0.exitCode == nil } }
    var terminationStatus: Int32 { state.withLock { $0.exitCode ?? 0 } }

    /// Called once with the ended process; at once when it has ended already.
    var terminationHandler: (@Sendable (WindowsProcess) -> Void)? {
        get { state.withLock { $0.handler } }
        set {
            let ended = state.withLock { state in
                state.handler = newValue
                return state.exitCode != nil
            }
            if ended { newValue?(self) }
        }
    }

    func waitUntilExit() {
        exited.wait()
        exited.signal()
    }

    /// Stops the child and everything it started. Windows has no polite request that a console
    /// program can answer, so this is the end for them all.
    func terminate() {
        if let job { TerminateJobObject(job, 1) }
    }

    /// Whether a process with this id runs, one that belongs to someone else included.
    static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        guard let process = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(pid)) else {
            return GetLastError() == DWORD(ERROR_ACCESS_DENIED)
        }
        defer { CloseHandle(process) }
        // An ended process keeps its id for as long as someone has a handle to it.
        return WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT)
    }

    func run() throws {
        guard let executableURL else { throw Failure(call: "run", code: DWORD(ERROR_FILE_NOT_FOUND)) }
        guard let job = CreateJobObjectW(nil, nil) else { throw Self.lastError("CreateJobObjectW") }
        self.job = job

        var toClose: [HANDLE] = []
        defer { toClose.forEach { CloseHandle($0) } }
        func inheritable(_ stream: Any?, _ end: KeyPath<Pipe, FileHandle>, write: Bool) throws -> HANDLE {
            var copy: HANDLE?
            let source: HANDLE? = switch stream {
            case let pipe as Pipe: pipe[keyPath: end]._handle
            case let file as FileHandle where file !== FileHandle.nullDevice: file._handle
            default: nil
            }
            if let source {
                guard DuplicateHandle(
                    GetCurrentProcess(), source, GetCurrentProcess(), &copy, 0, true, DWORD(DUPLICATE_SAME_ACCESS))
                else { throw Self.lastError("DuplicateHandle") }
            } else {
                var attributes = SECURITY_ATTRIBUTES(
                    nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil, bInheritHandle: true)
                copy = "NUL".withCString(encodedAs: UTF16.self) {
                    CreateFileW(
                        $0, write ? 0x4000_0000 : 0x8000_0000,  // GENERIC_WRITE, GENERIC_READ
                        DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &attributes, DWORD(OPEN_EXISTING), 0, nil)
                }
            }
            guard let copy, copy != INVALID_HANDLE_VALUE else { throw Self.lastError("CreateFileW") }
            toClose.append(copy)
            return copy
        }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.StartupInfo.hStdInput = try inheritable(standardInput, \.fileHandleForReading, write: false)
        startup.StartupInfo.hStdOutput = try inheritable(standardOutput, \.fileHandleForWriting, write: true)
        startup.StartupInfo.hStdError = try inheritable(standardError, \.fileHandleForWriting, write: true)

        var size: SIZE_T = 0
        InitializeProcThreadAttributeList(nil, 2, 0, &size)
        let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { list.deallocate() }
        let attributes = OpaquePointer(list)
        guard InitializeProcThreadAttributeList(attributes, 2, 0, &size) else {
            throw Self.lastError("InitializeProcThreadAttributeList")
        }
        defer { DeleteProcThreadAttributeList(attributes) }
        startup.lpAttributeList = attributes

        // PROC_THREAD_ATTRIBUTE_HANDLE_LIST and PROC_THREAD_ATTRIBUTE_JOB_LIST: macros that Swift
        // does not import.
        let handleListAttribute: DWORD_PTR = 0x0002_0002, jobListAttribute: DWORD_PTR = 0x0002_000D
        let handles = UnsafeMutableBufferPointer<HANDLE?>.allocate(capacity: toClose.count)
        defer { handles.deallocate() }
        _ = handles.initialize(from: toClose.map { Optional($0) })
        let jobs = UnsafeMutablePointer<HANDLE?>.allocate(capacity: 1)
        defer { jobs.deallocate() }
        jobs.initialize(to: job)
        guard UpdateProcThreadAttribute(
            attributes, 0, handleListAttribute, handles.baseAddress,
            SIZE_T(MemoryLayout<HANDLE?>.stride * handles.count), nil, nil),
            UpdateProcThreadAttribute(
                attributes, 0, jobListAttribute, jobs, SIZE_T(MemoryLayout<HANDLE?>.stride), nil, nil)
        else { throw Self.lastError("UpdateProcThreadAttribute") }

        let command = ([Self.nativePath(executableURL)] + (arguments ?? [])).map(Self.quoted).joined(separator: " ")
        var commandLine: [WCHAR] = Array(command.utf16) + [0]
        let block = (environment ?? ProcessInfo.processInfo.environment)
            .map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\0") + "\0\0"
        var environmentBlock: [WCHAR] = Array(block.utf16)
        var folderBuffer: [WCHAR] = []
        if let currentDirectoryURL { folderBuffer = Array(Self.nativePath(currentDirectoryURL).utf16) + [0] }

        var information = PROCESS_INFORMATION()
        let flags = DWORD(CREATE_UNICODE_ENVIRONMENT) | DWORD(EXTENDED_STARTUPINFO_PRESENT) | DWORD(CREATE_NO_WINDOW)
        let started = commandLine.withUnsafeMutableBufferPointer { command in
            environmentBlock.withUnsafeMutableBufferPointer { environment in
                folderBuffer.withUnsafeMutableBufferPointer { folder in
                    withUnsafeMutablePointer(to: &startup) { startup in
                        startup.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) {
                            CreateProcessW(
                                nil, command.baseAddress, nil, nil, true, flags, environment.baseAddress,
                                folder.isEmpty ? nil : UnsafePointer(folder.baseAddress), $0, &information)
                        }
                    }
                }
            }
        }
        guard started else { throw Self.lastError("CreateProcessW") }
        CloseHandle(information.hThread)
        let child = information.hProcess!
        process = child
        state.withLock { $0.pid = Int32(bitPattern: information.dwProcessId) }

        // The child has its own copies.
        (standardInput as? Pipe)?.fileHandleForReading.closeFile()
        (standardOutput as? Pipe)?.fileHandleForWriting.closeFile()
        (standardError as? Pipe)?.fileHandleForWriting.closeFile()

        nonisolated(unsafe) let waited = child
        Thread.detachNewThread { [self] in
            WaitForSingleObject(waited, INFINITE)
            var code: DWORD = 0
            GetExitCodeProcess(waited, &code)
            let handler = state.withLock { state in
                state.exitCode = Int32(bitPattern: code)
                return state.handler
            }
            exited.signal()
            handler?(self)
        }
    }

    /// `argument` as the C runtime's command line rules read it back.
    static func quoted(_ argument: String) -> String {
        // Scalars, not characters: a quote or a space with a combining mark is one other character.
        let special = " \t\n\u{0B}\"".unicodeScalars
        if !argument.isEmpty, !argument.unicodeScalars.contains(where: special.contains) { return argument }
        var result = "\"", backslashes = 0
        for character in argument.unicodeScalars {
            if character == "\\" { backslashes += 1; continue }
            if character == "\"" { result += String(repeating: "\\", count: backslashes * 2 + 1) } else {
                result += String(repeating: "\\", count: backslashes)
            }
            backslashes = 0
            result.unicodeScalars.append(character)
        }
        return result + String(repeating: "\\", count: backslashes * 2) + "\""
    }

    private static func nativePath(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { (path: UnsafePointer<CChar>?) -> String in
            path.map { String(cString: $0) } ?? url.path
        }
    }

    private static func lastError(_ call: String) -> Failure { Failure(call: call, code: GetLastError()) }
}
#endif
