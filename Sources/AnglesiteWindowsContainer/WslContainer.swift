#if os(Windows)
import AnglesiteCore
import CWslc
import Foundation
import Synchronization
import WinSDK

/// One running container.
final class WslContainer: @unchecked Sendable {
    private let handle: WslcContainer
    /// The processes that haven't ended. When the container stops, the API can leave out the end of
    /// some of them.
    private let running = Mutex<[ObjectIdentifier: GuestProcess]>([:])

    init(handle: WslcContainer) { self.handle = handle }

    /// Starts a process in the container, and doesn't wait for its end.
    ///
    /// - Parameters:
    ///   - keepsOutput: Whether the output is also in the result. Not for a process that runs as long
    ///     as the site is open.
    ///   - takesInput: Whether ``GuestProcess/write(_:)`` can send it text.
    ///   - onLine: Gets each line of output when it comes.
    func start(
        _ argv: [String], environment: [String: String] = [:], workingDirectory: String = "/", keepsOutput: Bool,
        takesInput: Bool = false, onLine: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) throws -> GuestProcess {
        let arena = WslcArena()
        let settings = arena.array([WslcProcessSettings()])
        try wslc("describe the process") { WslcInitProcessSettings(settings) }
        try wslc("set the command") { WslcSetProcessSettingsCmdLine(settings, arena.list(argv), argv.count) }
        try wslc("set the folder") { WslcSetProcessSettingsWorkingDirectory(settings, arena.ansi(workingDirectory)) }
        let mark = "ANGLESITE_PROCESS=\(UUID().uuidString)"
        let variables = environment.map { "\($0.key)=\($0.value)" }.sorted() + [mark]
        try wslc("set the environment") {
            WslcSetProcessSettingsEnvVariables(settings, arena.list(variables), variables.count)
        }

        let process = GuestProcess(keepsOutput: keepsOutput, onLine: onLine) { [weak self] in
            _ = try? self?.start(["sh", "-c", Self.killScript, "kill", mark], keepsOutput: false) { _, _ in }
        }
        var new: WslcProcess?
        if takesInput {
            // With callbacks for the output, the API keeps the input too. So read and write its pipes here.
            try wslc("open the input") { WslcSetProcessSettingsFlags(settings, WSLC_PROCESS_FLAG_STDIN) }
            try wslc("start the process") { WslcCreateContainerProcess(handle, settings, &new, $0) }
            try process.usePipes(of: new!)
        } else {
            try process.useCallbacks(in: settings) {
                try wslc("start the process") { WslcCreateContainerProcess(handle, settings, &new, $0) }
                return new!
            }
        }
        running.withLock { $0[ObjectIdentifier(process)] = process }
        process.whenEnded { [weak self] in _ = self?.running.withLock { $0.removeValue(forKey: ObjectIdentifier(process)) } }
        return process
    }

    /// Kills each process that has the mark `$1` in its environment. The API can signal a container, but
    /// not a process in it (`WslcSignalProcess` answers "not supported"). A process gives its
    /// environment to the ones that it starts, so this finds these too. It looks again until there are
    /// none, because one can start while it looks.
    private static let killScript = """
        for try in 1 2 3 4 5 6 7 8 9 10; do
          found=$(grep -lsxzF "$1" /proc/[0-9]*/environ | cut -d/ -f3)
          [ -n "$found" ] || break
          kill -KILL $found 2>/dev/null
          sleep 0.1
        done
        """

    /// Stops the container with everything in it. What is on the site's disk stays.
    func stopAndDelete() throws {
        defer {
            for process in running.withLock({ Array($0.values) }) { process.end(GuestProcess.killed) }
            _ = WslcReleaseContainer(handle)
        }
        // SIGKILL, because the first process is `sleep`, and Linux keeps every other signal from it.
        try? wslc("stop the container") { WslcStopContainer(handle, WSLC_SIGNAL_SIGKILL, 5, $0) }
        try wslc("delete the container") { WslcDeleteContainer(handle, WSLC_DELETE_CONTAINER_FLAG_FORCE, $0) }
    }
}

/// A process in a container, with its output.
final class GuestProcess: @unchecked Sendable {
    /// What a shell gives for a process that was killed.
    static let killed: Int32 = 137

    private struct State {
        /// Bytes after the last line end, and all bytes, for each stream.
        var rest: [LogCenter.Stream: Data] = [:]
        var all: [LogCenter.Stream: Data] = [:]
        var exitCode: Int32?
        var atEnd: [@Sendable () -> Void] = []
    }

    private let state = Mutex(State())
    private let inputOrder = Mutex(())
    private let keepsOutput: Bool
    private let onLine: @Sendable (String, LogCenter.Stream) -> Void
    private let killAll: @Sendable () -> Void
    /// Set once, before anyone else has this process.
    private var handle: WslcProcess?
    private var input: HANDLE?

    init(
        keepsOutput: Bool, onLine: @escaping @Sendable (String, LogCenter.Stream) -> Void,
        killAll: @escaping @Sendable () -> Void
    ) {
        (self.keepsOutput, self.onLine, self.killAll) = (keepsOutput, onLine, killAll)
    }

    deinit {
        if let input { CloseHandle(input) }
        // Not here: this can be a thread of the API, in its last call for this process.
        if let handle {
            nonisolated(unsafe) let handle = handle
            DispatchQueue.global().async { _ = WslcReleaseProcess(handle) }
        }
    }

    /// Gets the output from the API's own threads.
    fileprivate func useCallbacks(
        in settings: UnsafeMutablePointer<WslcProcessSettings>, start: () throws -> WslcProcess
    ) throws {
        // The API holds this object until its last call, `onExit`.
        let context = Unmanaged.passRetained(self)
        let output: WslcStdIOCallback = { stream, data, count, context in
            guard let data, let context else { return }
            Unmanaged<GuestProcess>.fromOpaque(context).takeUnretainedValue()
                .receive(Data(bytes: data, count: Int(count)), stream == WSLC_PROCESS_IO_HANDLE_STDERR ? .stderr : .stdout)
        }
        var callbacks = WslcProcessCallbacks()
        callbacks.onStdOut = output
        callbacks.onStdErr = output
        callbacks.onExit = { code, context in
            guard let context else { return }
            Unmanaged<GuestProcess>.fromOpaque(context).takeRetainedValue().end(code)
        }
        do {
            try wslc("connect the output") { WslcSetProcessSettingsCallbacks(settings, &callbacks, context.toOpaque()) }
            handle = try start()
        } catch {
            context.release()
            throw error
        }
    }

    /// Gets the output from the process's pipes, with a thread for each, and keeps the pipe of its input.
    fileprivate func usePipes(of process: WslcProcess) throws {
        handle = process
        func pipe(_ which: WslcProcessIOHandle) throws -> HANDLE {
            var pipe: HANDLE?
            try wslc("open a pipe") { WslcGetProcessIOHandle(process, which, &pipe) }
            return pipe!
        }
        let group = DispatchGroup()
        for (which, stream) in [(WSLC_PROCESS_IO_HANDLE_STDOUT, LogCenter.Stream.stdout), (WSLC_PROCESS_IO_HANDLE_STDERR, .stderr)] {
            nonisolated(unsafe) let pipe = try pipe(which)
            group.enter()
            Thread.detachNewThread {
                var buffer = [UInt8](repeating: 0, count: 65536)
                var count: DWORD = 0
                while ReadFile(pipe, &buffer, DWORD(buffer.count), &count, nil), count > 0 {
                    self.receive(Data(buffer[..<Int(count)]), stream)
                }
                CloseHandle(pipe)
                group.leave()
            }
        }
        input = try pipe(WSLC_PROCESS_IO_HANDLE_STDIN)
        nonisolated(unsafe) let handle = process
        Thread.detachNewThread {
            var ended: HANDLE?
            var code: INT32 = Self.killed
            if WslcGetProcessExitEvent(handle, &ended) >= 0, let ended {
                WaitForSingleObject(ended, INFINITE)
                CloseHandle(ended)
                _ = WslcGetProcessExitCode(handle, &code)
            }
            group.wait()
            self.end(code)
        }
    }

    /// Sends text to a process that takes input. It waits until the process has room for it.
    func write(_ data: Data) throws {
        guard let input, exitCode == nil else { throw LocalContainerError.bootFailed("the process has ended") }
        try inputOrder.withLock { _ in
            var rest = Array(data)
            while !rest.isEmpty {
                var count: DWORD = 0
                guard WriteFile(input, rest, DWORD(rest.count), &count, nil) else {
                    throw LocalContainerError.bootFailed("couldn't write to the process (\(GetLastError()))")
                }
                rest.removeFirst(Int(count))
            }
        }
    }

    /// The exit code, or `nil` while the process runs.
    var exitCode: Int32? { state.withLock { $0.exitCode } }

    /// Waits for the end, and stops the process if the task is cancelled.
    func result() async -> ContainerExecResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in whenEnded { continuation.resume() } }
        } onCancel: {
            kill()
        }
        return state.withLock { state in
            func text(_ stream: LogCenter.Stream) -> String { String(decoding: state.all[stream] ?? Data(), as: UTF8.self) }
            return ContainerExecResult(exitCode: state.exitCode ?? Self.killed, stdout: text(.stdout), stderr: text(.stderr))
        }
    }

    /// Kills the process and what it started. It doesn't wait for the end.
    func kill() {
        if exitCode == nil { DispatchQueue.global().async(execute: killAll) }
    }

    /// Calls `action` after the end, at once when the process has ended already.
    func whenEnded(_ action: @escaping @Sendable () -> Void) {
        let ended = state.withLock { state in
            if state.exitCode == nil { state.atEnd.append(action) }
            return state.exitCode != nil
        }
        if ended { action() }
    }

    fileprivate func receive(_ data: Data, _ stream: LogCenter.Stream) {
        let lines = state.withLock { state in
            if keepsOutput { state.all[stream, default: Data()].append(data) }
            var rest = state.rest[stream, default: Data()] + data
            var lines: [Data] = []
            while let end = rest.firstIndex(of: 0x0A) {
                lines.append(rest[..<end])
                rest = Data(rest[rest.index(after: end)...])
            }
            state.rest[stream] = rest
            return lines
        }
        for line in lines { onLine(String(decoding: line, as: UTF8.self), stream) }
    }

    fileprivate func end(_ code: Int32) {
        let (rest, actions) = state.withLock { state in
            guard state.exitCode == nil else { return ([:], []) as ([LogCenter.Stream: Data], [@Sendable () -> Void]) }
            state.exitCode = code
            defer { (state.rest, state.atEnd) = ([:], []) }
            return (state.rest, state.atEnd)
        }
        for (stream, data) in rest where !data.isEmpty { onLine(String(decoding: data, as: UTF8.self), stream) }
        for action in actions { action() }
    }
}
#endif
