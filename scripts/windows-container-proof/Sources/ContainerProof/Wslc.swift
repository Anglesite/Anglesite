import CWslc
import Foundation
import WinSDK

struct ProofError: Error, CustomStringConvertible {
    let description: String
}

/// Runs one call of Microsoft's API, and turns a failure into an error that has Windows' own text.
func wslc(_ what: String, _ call: (UnsafeMutablePointer<PWSTR?>) -> HRESULT) throws {
    var message: PWSTR?
    let result = call(&message)
    defer { if let message { CoTaskMemFree(message) } }
    guard result < 0 else { return }
    let code = String(UInt32(bitPattern: result), radix: 16)
    throw ProofError(description: "\(what): 0x\(code) \(message.map { String(decodingCString: $0, as: UTF16.self) } ?? "")")
}

/// Memory that the API reads later. Its settings hold pointers to our strings and do not copy them.
final class Arena {
    private var blocks: [UnsafeMutableRawPointer] = []

    deinit { blocks.forEach { free($0) } }

    func array<T>(_ values: [T]) -> UnsafeMutablePointer<T> {
        let block = malloc(max(1, values.count * MemoryLayout<T>.stride))!
        blocks.append(block)
        let typed = block.bindMemory(to: T.self, capacity: values.count)
        typed.initialize(from: values, count: values.count)
        return typed
    }

    func ansi(_ string: String) -> UnsafePointer<CChar> { UnsafePointer(array(string.utf8CString.map { $0 })) }
    func wide(_ string: String) -> UnsafePointer<WCHAR> { UnsafePointer(array(Array(string.utf16) + [0])) }
}

/// The output and the end of a process in the container. The API calls back on its own threads.
final class ProcessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let ended = DispatchSemaphore(value: 0)
    private var data = Data()
    private var code: Int32?
    private let echo: String?

    init(echo: String?) { self.echo = echo }

    func append(_ bytes: UnsafePointer<BYTE>, _ count: UInt32) {
        let chunk = Data(bytes: bytes, count: Int(count))
        lock.withLock { data.append(chunk) }
        guard let echo else { return }
        for line in String(decoding: chunk, as: UTF8.self).split(whereSeparator: \.isNewline) where !line.contains("[200]") {
            print("  [\(echo)] \(line)")
        }
    }

    func end(_ exitCode: Int32) {
        lock.withLock { code = exitCode }
        ended.signal()
    }

    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    var exitCode: Int32? { lock.withLock { code } }

    func wait(seconds: Double) -> Int32? {
        ended.wait(timeout: .now() + seconds) == .success ? exitCode : nil
    }
}

/// A session: one Linux virtual machine, with its own disk file in `storage`.
final class Session {
    private let handle: WslcSession

    init(name: String, storage: URL, cpus: UInt32, memoryMB: UInt32) throws {
        let arena = Arena()
        let settings = arena.array([WslcSessionSettings()])
        try wslc("session settings") { _ in
            WslcInitSessionSettings(arena.wide(name), arena.wide(storage.windowsPath), settings)
        }
        try wslc("CPU count") { _ in WslcSetSessionSettingsCpuCount(settings, cpus) }
        try wslc("memory") { _ in WslcSetSessionSettingsMemory(settings, memoryMB) }
        var session: WslcSession?
        try wslc("create session") { WslcCreateSession(settings, &session, $0) }
        guard let session else { throw ProofError(description: "create session: no session") }
        handle = session
    }

    func pull(_ image: String) throws {
        let arena = Arena()
        var options = WslcPullImageOptions()
        options.uri = arena.ansi(image)
        try wslc("pull image") { WslcPullSessionImage(handle, &options, $0) }
    }

    func createVolume(_ name: String, gigabytes: UInt64) throws {
        let arena = Arena()
        var options = WslcVhdRequirements()
        options.name = arena.ansi(name)
        options.sizeBytes = gigabytes << 30
        options.type = WSLC_VHD_TYPE_DYNAMIC
        try wslc("create volume") { WslcCreateSessionVhdVolume(handle, &options, $0) }
    }

    /// Starts the container as `PodmanContainerControl` does on Linux: it only waits, and the real
    /// work runs as more processes in it.
    func startContainer(
        image: String, name: String, source: URL, volume: String, ports: [UInt16]
    ) throws -> Container {
        let arena = Arena()
        let process = arena.array([WslcProcessSettings()])
        try wslc("process settings") { _ in WslcInitProcessSettings(process) }
        let command = arena.array(["sleep", "infinity"].map { Optional(arena.ansi($0)) })
        try wslc("command") { _ in WslcSetProcessSettingsCmdLine(process, command, 2) }

        let settings = arena.array([WslcContainerSettings()])
        try wslc("container settings") { _ in WslcInitContainerSettings(arena.ansi(image), settings) }
        try wslc("name") { _ in WslcSetContainerSettingsName(settings, arena.ansi(name)) }
        try wslc("first process") { _ in WslcSetContainerSettingsInitProcess(settings, process) }
        try wslc("network") { _ in
            WslcSetContainerSettingsNetworkingMode(settings, WSLC_CONTAINER_NETWORKING_MODE_BRIDGED)
        }
        // With no address, the API opens the port on 127.0.0.1 only.
        let mappings = ports.map { port in
            WslcContainerPortMapping(
                windowsPort: port, containerPort: port, protocol: WSLC_PORT_PROTOCOL_TCP, windowsAddress: nil)
        }
        try wslc("ports") { _ in
            WslcSetContainerSettingsPortMappings(settings, arena.array(mappings), UInt32(mappings.count))
        }
        let share = WslcContainerVolume(
            windowsPath: arena.wide(source.windowsPath), containerPath: arena.ansi(Guest.share), readOnly: true)
        try wslc("share") { _ in WslcSetContainerSettingsVolumes(settings, arena.array([share]), 1) }
        let disk = WslcContainerNamedVolume(
            name: arena.ansi(volume), containerPath: arena.ansi(Guest.workspace), readOnly: false)
        try wslc("volume") { _ in WslcSetContainerSettingsNamedVolumes(settings, arena.array([disk]), 1) }

        var container: WslcContainer?
        try wslc("create container") { WslcCreateContainer(handle, settings, &container, $0) }
        guard let container else { throw ProofError(description: "create container: no container") }
        try wslc("start container") { WslcStartContainer(container, WSLC_CONTAINER_START_FLAG_NONE, $0) }
        return Container(handle: container)
    }

    /// Stops the virtual machine. The disk file stays.
    func terminate() throws {
        try wslc("terminate session") { _ in WslcTerminateSession(handle) }
        _ = WslcReleaseSession(handle)
    }
}

final class Container {
    private let handle: WslcContainer

    init(handle: WslcContainer) { self.handle = handle }

    /// Starts a shell command in the container, and does not wait for its end.
    func spawn(_ script: String, echo: String? = nil) throws -> ProcessOutput {
        let arena = Arena()
        let settings = arena.array([WslcProcessSettings()])
        try wslc("process settings") { _ in WslcInitProcessSettings(settings) }
        let command = arena.array(["sh", "-lc", script].map { Optional(arena.ansi($0)) })
        try wslc("command") { _ in WslcSetProcessSettingsCmdLine(settings, command, 3) }

        let output = ProcessOutput(echo: echo)
        let context = Unmanaged.passRetained(output)
        let receive: WslcStdIOCallback = { _, data, count, context in
            guard let data, let context else { return }
            Unmanaged<ProcessOutput>.fromOpaque(context).takeUnretainedValue().append(data, count)
        }
        var callbacks = WslcProcessCallbacks()
        callbacks.onStdOut = receive
        callbacks.onStdErr = receive
        callbacks.onExit = { code, context in
            guard let context else { return }
            Unmanaged<ProcessOutput>.fromOpaque(context).takeRetainedValue().end(code)
        }
        try wslc("callbacks") { _ in WslcSetProcessSettingsCallbacks(settings, &callbacks, context.toOpaque()) }
        var process: WslcProcess?
        do {
            try wslc("start process") { WslcCreateContainerProcess(handle, settings, &process, $0) }
        } catch {
            context.release()
            throw error
        }
        return output
    }

    /// Runs a shell command in the container to its end.
    @discardableResult
    func run(_ script: String, seconds: Double = 600) throws -> String {
        let output = try spawn(script)
        guard let code = output.wait(seconds: seconds) else {
            throw ProofError(description: "`\(script)` did not end in \(Int(seconds)) s: \(output.text)")
        }
        guard code == 0 else { throw ProofError(description: "`\(script)` failed with \(code): \(output.text)") }
        return output.text
    }

    func stopAndDelete() throws {
        try wslc("stop container") { WslcStopContainer(handle, WSLC_SIGNAL_SIGTERM, 5, $0) }
        try wslc("delete container") { WslcDeleteContainer(handle, WSLC_DELETE_CONTAINER_FLAG_FORCE, $0) }
        _ = WslcReleaseContainer(handle)
    }
}

extension URL {
    /// `D:\site`, and not `/D:/site`.
    var windowsPath: String { withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\") }
}
