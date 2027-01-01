#if os(Windows)
import AnglesiteCore
import Foundation
import FoundationNetworking
import WinSDK

/// `LocalContainerControl` on Windows (#569), with Microsoft's WSL containers. It runs the same image
/// as the Mac and Linux apps, in one small virtual machine that runs only while a site is open.
///
/// Unlike there, the guest's copy of a site stays on a disk from one open to the next
/// (``KeptSiteCopy``), because a large site takes minutes to copy and to install. The host's `Source/`
/// stays the only original: each open brings the copy to what the host has.
public actor WslContainerControl: LocalContainerControl {
    /// What the app gives its virtual machine, and where it is.
    public struct Options: Sendable {
        /// The container image, with its digest.
        public var image: String
        /// The folder for the virtual machine's disk. It gets the image and the copies of the sites.
        public var storage: URL
        /// The memory that the virtual machine can use. Windows gives only what it does use.
        public var memoryMB: Int
        /// How long the first page of a site can take. A large site on a slow PC installs and reads
        /// for minutes at its first open. An Astro that ends stops the wait at once.
        public var readyTimeout: Duration

        /// - Parameters:
        ///   - image: The image that this build of the app pins.
        ///   - storage: A folder that only this app uses.
        public init(
            image: String = Options.defaultImage(), storage: URL = Options.defaultStorage,
            memoryMB: Int = 4096, readyTimeout: Duration = .seconds(600)
        ) {
            (self.image, self.storage, self.memoryMB, self.readyTimeout) = (image, storage, memoryMB, readyTimeout)
        }

        /// The image that this build pins, or `ANGLESITE_DEV_IMAGE` of a developer. Both the Linux app
        /// and this one run the published Linux image.
        public static func defaultImage(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
            if let override = environment["ANGLESITE_DEV_IMAGE"], !override.isEmpty { return override }
            return LinuxDevImagePin.reference ?? ""
        }

        /// `%LOCALAPPDATA%\Anglesite\Containers`. It doesn't roam, and a backup of it has no use.
        public static var defaultStorage: URL {
            let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { URL(filePath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "AppData/Local")
            return local.appending(path: "Anglesite/Containers", directoryHint: .isDirectory)
        }
    }

    private enum Guest {
        static let share = "/run/anglesite-source"
        static let workspace = "/workspace"
        static let site = "/workspace/site"
        static let previewPort = UInt16(DevServer.defaultPort)
        static let mcpPort: UInt16 = 4399
        /// The image has no `/etc/hosts`, and without it `localhost` is a question for the DNS server. So
        /// is the container's own name, which git wants each time that it writes down a change of a
        /// branch. The DNS server of a WSL container doesn't answer that, and git waits ten seconds.
        static let hosts = #"printf '127.0.0.1\tlocalhost %s\n::1\tlocalhost\n' "$(cat /proc/sys/kernel/hostname)" > /etc/hosts"#
        /// `0.0.0.0` is the container's own network. On the PC the ports are on 127.0.0.1 only.
        static let mcpCommand = "ANGLESITE_MCP_TRANSPORT=http ANGLESITE_MCP_HOST=0.0.0.0 "
            + "ANGLESITE_MCP_PORT=\(mcpPort) ANGLESITE_PROJECT_ROOT=\(site) "
            + "node /usr/local/lib/anglesite-mcp/server/index.mjs"
    }

    private let options: Options
    private var containers: [String: WslContainer] = [:]
    /// The running virtual machine, and how many sites use it or wait for it.
    private var machine: Task<WslMachine, any Error>?
    private var machineUsers = 0
    /// The end of the last one. The next one uses the same disk, so it must wait.
    private var machineStop: Task<Void, Never>?
    /// Ends when the download of the image does.
    private var imageDownload: Task<Void, Never>?

    public init(options: Options = Options()) { self.options = options }

    /// The parts of Windows that the PC needs before a site can open. Empty when all are there.
    public static func missingParts() async throws -> [WslPart] {
        try await blocking { try WslMachine.missingParts() }
    }

    /// Runs Microsoft's installer for the missing parts, and waits for its end, which can take minutes.
    /// Call it in a program that runs as an administrator.
    ///
    /// - Returns: `true` when Windows must restart first.
    public static func installMissingParts() throws -> Bool { try WslMachine.installMissingParts() }

    // MARK: Start and stop

    public func start(
        siteID: String, sourceRepo: URL, ref: String, onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> LocalContainerSession {
        try await start(siteID: siteID, sourceRepo: sourceRepo, ref: ref, previewWorkerConfig: nil, onOutput: onOutput)
    }

    /// Opens the site: the virtual machine, the image, the container with the site's disk, the copy of
    /// the site, and then Astro and the MCP server. It returns when the first page comes. If a step
    /// fails or the task is cancelled, it takes down what it started.
    public func start(
        siteID: String, sourceRepo: URL, ref: String, previewWorkerConfig: String?,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> LocalContainerSession {
        let source = try SourceRepoPrecondition.cloneSource(for: sourceRepo)
        let machine = try await useMachine()
        var started: WslContainer?
        do {
            let name = Self.containerName(for: siteID)
            let image = options.image
            let ports = try Self.freePorts(2)
            let settings = WslMachine.ContainerSettings(
                name: name, image: image, share: (source, Guest.share), disk: (name, Guest.workspace),
                ports: [(ports[0], Guest.previewPort), (ports[1], Guest.mcpPort)])
            try await Self.blocking {
                try machine.deleteContainer(named: name)
                try machine.createDisk(name, gigabytes: 64)
            }
            let container = try await startContainer(settings, in: machine, onOutput: onOutput)
            started = container
            try Task.checkCancellation()

            try await Self.run(["sh", "-c", Guest.hosts], in: container, label: "hosts", onOutput: onOutput)
            do {
                try await Self.run(
                    KeptSiteCopy.prepareArgv(share: Guest.share, siteDirectory: Guest.site, ref: ref),
                    in: container, label: "clone", onOutput: onOutput)
            } catch let error as LocalContainerError {
                if case .bootFailed(let detail) = error { throw LocalContainerError.cloneFailed(detail) }
                throw error
            }
            try Task.checkCancellation()

            let astroCommand = PreviewDevServer.launchArgv(
                siteDirectory: Guest.site, port: Int(Guest.previewPort), host: "0.0.0.0",
                cloudflareConfig: previewWorkerConfig, keepsCopy: true)
            let astro = try await Self.blocking {
                let astro = try container.start(astroCommand, keepsOutput: false) { onOutput("[astro] \($0)", $1) }
                _ = try container.start(["sh", "-lc", Guest.mcpCommand], keepsOutput: false) { onOutput("[mcp] \($0)", $1) }
                return astro
            }
            let preview = URL(string: "http://127.0.0.1:\(ports[0])")!
            try await waitUntilServing(preview, astro: astro)
            containers[siteID] = container
            return LocalContainerSession(previewURL: preview, mcpURL: URL(string: "http://127.0.0.1:\(ports[1])/mcp")!)
        } catch {
            if let started { try? await Self.blocking { try started.stopAndDelete() } }
            await leaveMachine()
            throw Self.localError(error)
        }
    }

    /// Starts a container, and downloads its image first when it isn't there. Two windows can open a site
    /// at the same time: the second one then waits for the download of the first.
    private func startContainer(
        _ settings: WslMachine.ContainerSettings, in machine: WslMachine, canDownload: Bool = true,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> WslContainer {
        if let imageDownload {
            onOutput(ImagePreparationLog.waiting, .stdout)
            await imageDownload.value
            onOutput(ImagePreparationLog.finished, .stdout)
        }
        do {
            return try await Self.blocking { try machine.startContainer(settings) }
        } catch let failure as WslcFailure where failure.code == WslcFailure.imageNotFound && canDownload {
            try Task.checkCancellation()
            // Another window can have begun it in the meantime, and the first one can have stopped.
            let isFirst = imageDownload == nil
            if isFirst {
                let (ended, end) = AsyncStream<Void>.makeStream()
                imageDownload = Task { for await _ in ended {} }
                defer {
                    imageDownload = nil
                    end.finish()
                }
                try await Self.download(settings.image, to: machine, onOutput: onOutput)
            }
            return try await startContainer(settings, in: machine, canDownload: !isFirst, onOutput: onOutput)
        }
    }

    /// Stops the site's container. The virtual machine stops with the last one and gives its memory
    /// back. The copy of the site stays on its disk.
    public func stop(siteID: String) async throws {
        guard let container = containers.removeValue(forKey: siteID) else { return }
        do {
            try await Self.blocking { try container.stopAndDelete() }
        } catch {
            await leaveMachine()
            throw Self.localError(error)
        }
        await leaveMachine()
    }

    private func useMachine() async throws -> WslMachine {
        machineUsers += 1
        await machineStop?.value
        let options = options
        let task = machine ?? Task {
            try await Self.blocking {
                let missing = try WslMachine.missingParts()
                guard missing.isEmpty else {
                    throw LocalContainerError.runtimeMissing("this PC needs \(missing.map(\.rawValue).joined(separator: " and "))")
                }
                return try WslMachine(
                    name: "Anglesite", storage: options.storage,
                    processors: ProcessInfo.processInfo.activeProcessorCount, memoryMB: options.memoryMB)
            }
        }
        machine = task
        do {
            return try await task.value
        } catch {
            await leaveMachine()
            throw Self.localError(error)
        }
    }

    private func leaveMachine() async {
        machineUsers -= 1
        guard machineUsers == 0, let old = machine else { return }
        machine = nil
        let stop = Task {
            guard let machine = try? await old.value else { return }
            try? await Self.blocking { try machine.stop() }
        }
        machineStop = stop
        await stop.value
    }

    /// Downloads the image, one time for each version of the app that pins a new one, and then deletes
    /// the older ones. The lines are the same as for the Mac's first start, so a window shows them the same.
    private static func download(
        _ image: String, to machine: WslMachine, onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws {
        onOutput(ImagePreparationLog.started, .stdout)
        let state = DownloadState()
        try await withTaskCancellationHandler {
            try await blocking {
                let old = (try? machine.images()) ?? []
                do {
                    try machine.pull(image) { done, all in
                        if let percent = state.newPercent(done: done, all: all) {
                            onOutput(ImagePreparationLog.progress(percent), .stdout)
                        }
                        return !state.isCancelled
                    }
                } catch let failure as WslcFailure {
                    if state.isCancelled { throw CancellationError() }
                    switch failure.code {
                    case WslcFailure.registryBlocked: throw LocalContainerError.blockedByOrganization("\(failure)")
                    case WslcFailure.imageNotFound: throw LocalContainerError.imageUnavailable("\(failure)")
                    default: throw LocalContainerError.imageDownloadFailed("\(failure)")
                    }
                }
                for image in old { try? machine.deleteImage(image) }
            }
        } onCancel: {
            state.cancel()
        }
        onOutput(ImagePreparationLog.finished, .stdout)
    }

    private func waitUntilServing(_ url: URL, astro: GuestProcess) async throws {
        var request = URLRequest(url: url)
        // The first request makes Astro read the whole site, and a request that we give up does not
        // stop that work.
        request.timeoutInterval = 60
        let deadline = ContinuousClock.now + options.readyTimeout
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let code = astro.exitCode { throw LocalContainerError.bootFailed("Astro ended with exit code \(code)") }
            if (try? await LocalHTTP.answer(to: request, until: { _ in true })) != nil { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw LocalContainerError.bootFailed("the preview did not answer in \(options.readyTimeout)")
    }

    // MARK: Commands in the guest

    public func exec(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> ContainerExecResult {
        let container = try running(siteID)
        return try await Self.blocking {
            try container.start(
                argv, environment: environment, workingDirectory: workingDirectory, keepsOutput: true, onLine: onOutput)
        }.result()
    }

    public func execInteractive(
        siteID: String, argv: [String], environment: [String: String], workingDirectory: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> InteractiveExecHandle {
        let container = try running(siteID)
        let process = try await Self.blocking {
            try container.start(
                argv, environment: environment, workingDirectory: workingDirectory, keepsOutput: false, takesInput: true,
                onLine: onOutput)
        }
        return InteractiveExecHandle(
            write: { data in try await Self.blocking { try process.write(data) } },
            terminate: {
                process.kill()
                _ = await process.result()
            })
    }

    private func running(_ siteID: String) throws -> WslContainer {
        guard let container = containers[siteID] else {
            throw LocalContainerError.bootFailed("no running container for site \(siteID)")
        }
        return container
    }

    private static func run(
        _ argv: [String], in container: WslContainer, label: String,
        onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws {
        let result = try await blocking {
            try container.start(argv, keepsOutput: true) { onOutput("[\(label)] \($0)", $1) }
        }.result()
        guard result.exitCode == 0 else {
            throw LocalContainerError.bootFailed("\(label) failed (exit \(result.exitCode)): \(result.stderr)")
        }
    }

    /// Not there yet on Windows, as on Linux (#571). The runtime then opens the preview without it.
    public func startWorkersDev(
        siteID: String, workers: [WorkerDescriptor], onOutput: @escaping @Sendable (String, LogCenter.Stream) -> Void
    ) async throws -> URL {
        throw LocalContainerError.bootFailed("the local Worker is not yet supported on Windows (#569)")
    }

    public func stopWorkersDev(siteID: String) async throws {}

    // MARK: Helpers

    /// Runs a call that waits for Windows on a thread where waiting is allowed.
    private static func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            waitingCalls.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private static let waitingCalls = DispatchQueue(label: "io.dwk.anglesite.wsl-container", attributes: .concurrent)

    /// A name for the site's container and for its disk. Site IDs are UUIDs, but the name must never have
    /// a character that the API refuses.
    static func containerName(for siteID: String) -> String {
        "anglesite-" + String(siteID.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "-" })
    }

    static func localError(_ error: any Error) -> any Error {
        guard let failure = error as? WslcFailure else { return error }
        return switch failure.code {
        case WslcFailure.containersTurnedOff: LocalContainerError.blockedByOrganization("\(failure)")
        case WslcFailure.noVirtualization: LocalContainerError.virtualizationUnavailable
        default: LocalContainerError.bootFailed("\(failure)")
        }
    }

    /// Ports on 127.0.0.1 that nobody uses. The API takes only fixed numbers.
    static func freePorts(_ count: Int) throws -> [UInt16] {
        var data = WSADATA()
        WSAStartup(0x0202, &data)
        defer { WSACleanup() }
        var sockets: [SOCKET] = []
        // All stay open to the end, so that no number comes twice.
        defer { sockets.forEach { _ = closesocket($0) } }
        return try (0..<count).map { _ in
            let new = socket(AF_INET, SOCK_STREAM, 0)
            guard new != INVALID_SOCKET else { throw LocalContainerError.bootFailed("no socket (\(WSAGetLastError()))") }
            sockets.append(new)
            var address = sockaddr_in()
            address.sin_family = ADDRESS_FAMILY(AF_INET)
            address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
            var size = Int32(MemoryLayout<sockaddr_in>.size)
            let result = withUnsafeMutableBytes(of: &address) { bytes in
                let pointer = bytes.baseAddress!.assumingMemoryBound(to: sockaddr.self)
                return bind(new, pointer, size) == 0 ? getsockname(new, pointer, &size) : SOCKET_ERROR
            }
            guard result == 0 else { throw LocalContainerError.bootFailed("no free port (\(WSAGetLastError()))") }
            return UInt16(bigEndian: address.sin_port)
        }
    }
}

/// What a download and its task tell each other.
private final class DownloadState: @unchecked Sendable {
    private let lock = NSLock()
    private var percent = -1
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    /// The new whole percentage, or `nil` when it isn't higher. It can get lower while the registry still
    /// names more parts.
    func newPercent(done: Int64, all: Int64) -> Int? {
        guard all > 0 else { return nil }
        let new = Int(done * 100 / all)
        return lock.withLock {
            guard new > percent else { return nil }
            percent = new
            return new
        }
    }
}
#endif
