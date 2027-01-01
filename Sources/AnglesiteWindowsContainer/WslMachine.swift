#if os(Windows)
import AnglesiteCore
import CWslc
import Foundation
import Synchronization
import WinSDK

/// A part of Windows that the containers need.
public enum WslPart: String, CaseIterable, Sendable {
    case virtualMachinePlatform = "Virtual Machine Platform"
    case package = "Windows Subsystem for Linux"
    /// Not a part of Windows: the PC's own parts are newer than this version of the app can use.
    case newerApp = "a newer version of Anglesite"

    var flag: WslcComponentFlags {
        switch self {
        case .virtualMachinePlatform: WSLC_COMPONENT_FLAG_VIRTUAL_MACHINE_PLATFORM
        case .package: WSLC_COMPONENT_FLAG_WSL_PACKAGE
        case .newerApp: WSLC_COMPONENT_FLAG_SDK_NEEDS_UPDATE
        }
    }
}

/// The one Linux virtual machine of the app, in which each open site has a container. Its disk, with
/// the image and the copies of the sites, is in a folder and stays when the machine stops.
///
/// Every function here waits for Windows, so none may run on the threads of Swift's own tasks.
final class WslMachine: @unchecked Sendable {
    private let session: WslcSession

    /// The API is COM, and wants its callers in the multithreaded apartment. A window's thread is in
    /// another one. While this is set, Windows takes every thread without an apartment for a
    /// multithreaded one, and the threads that call the API are such threads.
    private static let apartment: Void = {
        var cookie: CO_MTA_USAGE_COOKIE?
        CoIncrementMTAUsage(&cookie)
    }()

    /// The parts of Windows that the PC needs first, or an empty list.
    static func missingParts() throws -> [WslPart] {
        _ = apartment
        var missing = WSLC_COMPONENT_FLAG_NONE
        try wslc("look for missing parts") { WslcGetMissingComponents(&missing) }
        return WslPart.allCases.filter { missing.rawValue & $0.flag.rawValue != 0 }
    }

    /// Runs Microsoft's installer for what is missing. It needs the rights of an administrator.
    ///
    /// - Returns: `true` when the parts work only after a restart of Windows.
    static func installMissingParts() throws -> Bool {
        let parts = try missingParts().filter { $0 != .newerApp }
        let flags = WslcComponentFlags(rawValue: parts.reduce(0) { $0 | $1.flag.rawValue })
        do {
            try wslc("turn on Linux containers") { WslcInstallWithDependencies(flags, WSLC_INSTALL_OPTION_NONE, nil, nil) }
        } catch let failure as WslcFailure where failure.code == WslcFailure.needsRestart {
            return true
        }
        return try !missingParts().isEmpty
    }

    init(name: String, storage: URL, processors: Int, memoryMB: Int) throws {
        _ = Self.apartment
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let arena = WslcArena()
        let settings = arena.array([WslcSessionSettings()])
        try wslc("describe the virtual machine") {
            WslcInitSessionSettings(arena.wide(name), arena.wide(storage.windowsPath), settings)
        }
        try wslc("set the processors") { WslcSetSessionSettingsCpuCount(settings, UInt32(processors)) }
        try wslc("set the memory") { WslcSetSessionSettingsMemory(settings, UInt32(memoryMB)) }
        var new: WslcSession?
        try wslc("start the virtual machine") { WslcCreateSession(settings, &new, $0) }
        session = new!
    }

    /// Stops the machine and gives its memory back. The disk stays.
    func stop() throws {
        defer { _ = WslcReleaseSession(session) }
        try wslc("stop the virtual machine") { WslcTerminateSession(session) }
    }

    // MARK: Images and disks

    /// Downloads `image`.
    ///
    /// - Parameter onProgress: Gets the bytes that are here and the bytes of the parts that the
    ///   registry has named so far. It answers whether to go on.
    func pull(_ image: String, onProgress: @escaping @Sendable (Int64, Int64) -> Bool) throws {
        final class Progress: Sendable {
            let parts = Mutex<[String: (done: UInt64, all: UInt64)]>([:])
            let report: @Sendable (Int64, Int64) -> Bool
            init(_ report: @escaping @Sendable (Int64, Int64) -> Bool) { self.report = report }
        }
        let progress = Progress(onProgress)
        let arena = WslcArena()
        var options = WslcPullImageOptions()
        options.uri = arena.ansi(image)
        options.progressCallbackContext = Unmanaged.passUnretained(progress).toOpaque()
        options.progressCallback = { message, context in
            guard let message = message?.pointee, let context else { return S_OK }
            let progress = Unmanaged<Progress>.fromOpaque(context).takeUnretainedValue()
            let (done, all) = progress.parts.withLock { parts in
                if message.status == WSLC_IMAGE_PROGRESS_STATUS_DOWNLOADING, message.detail.totalBytes > 0, let id = message.id {
                    parts[String(cString: id)] = (message.detail.currentBytes, message.detail.totalBytes)
                }
                return parts.values.reduce(into: (Int64(0), Int64(0))) { $0.0 += Int64($1.done); $0.1 += Int64($1.all) }
            }
            return progress.report(done, all) ? S_OK : WslcFailure.stop
        }
        try withExtendedLifetime(progress) {
            try wslc("download the container image") { WslcPullSessionImage(session, &options, $0) }
        }
    }

    /// The images on the machine's disk, by ID.
    func images() throws -> [String] {
        var list: UnsafeMutablePointer<WslcImageInfo>?
        var count: UInt32 = 0
        try wslc("list the images") { WslcListSessionImages(session, &list, &count) }
        defer { CoTaskMemFree(list) }
        return UnsafeBufferPointer(start: list, count: Int(count)).map { image in
            withUnsafeBytes(of: image.sha256) { "sha256:" + $0.map { String(format: "%02x", $0) }.joined() }
        }
    }

    func deleteImage(_ id: String) throws {
        try wslc("delete an old image") { message in id.withCString { WslcDeleteSessionImage(session, $0, message) } }
    }

    /// Makes a disk with the name `name`, which grows with what is on it. When it is there already, this
    /// does nothing.
    func createDisk(_ name: String, gigabytes: UInt64) throws {
        let arena = WslcArena()
        var options = WslcVhdRequirements()
        options.name = arena.ansi(name)
        options.sizeBytes = gigabytes << 30
        options.type = WSLC_VHD_TYPE_DYNAMIC
        do {
            try wslc("make the site's disk") { WslcCreateSessionVhdVolume(session, &options, $0) }
        } catch let failure as WslcFailure where failure.code == WslcFailure.alreadyExists {}
    }

    // MARK: Containers

    struct ContainerSettings {
        var name: String
        var image: String
        /// The site on the PC, and where the container sees it. The container can't change it.
        var share: (folder: URL, path: String)
        /// The site's own disk, and where the container sees it.
        var disk: (name: String, path: String)
        /// Ports on `127.0.0.1` of the PC, and the container's ports behind them.
        var ports: [(host: UInt16, guest: UInt16)]
    }

    /// Starts a container that only waits. The work runs as more processes in it.
    func startContainer(_ wanted: ContainerSettings) throws -> WslContainer {
        let arena = WslcArena()
        let process = arena.array([WslcProcessSettings()])
        try wslc("describe the first process") { WslcInitProcessSettings(process) }
        try wslc("set the first command") { WslcSetProcessSettingsCmdLine(process, arena.list(["sleep", "infinity"]), 2) }

        let settings = arena.array([WslcContainerSettings()])
        try wslc("describe the container") { WslcInitContainerSettings(arena.ansi(wanted.image), settings) }
        try wslc("name the container") { WslcSetContainerSettingsName(settings, arena.ansi(wanted.name)) }
        try wslc("set the first process") { WslcSetContainerSettingsInitProcess(settings, process) }
        try wslc("set the network") {
            WslcSetContainerSettingsNetworkingMode(settings, WSLC_CONTAINER_NETWORKING_MODE_BRIDGED)
        }
        // With no address, the API opens a port on 127.0.0.1 only.
        let ports = wanted.ports.map {
            WslcContainerPortMapping(
                windowsPort: $0.host, containerPort: $0.guest, protocol: WSLC_PORT_PROTOCOL_TCP, windowsAddress: nil)
        }
        try wslc("set the ports") { WslcSetContainerSettingsPortMappings(settings, arena.array(ports), UInt32(ports.count)) }
        let share = WslcContainerVolume(
            windowsPath: arena.wide(wanted.share.folder.windowsPath), containerPath: arena.ansi(wanted.share.path), readOnly: true)
        try wslc("share the site") { WslcSetContainerSettingsVolumes(settings, arena.array([share]), 1) }
        let disk = WslcContainerNamedVolume(
            name: arena.ansi(wanted.disk.name), containerPath: arena.ansi(wanted.disk.path), readOnly: false)
        try wslc("connect the site's disk") { WslcSetContainerSettingsNamedVolumes(settings, arena.array([disk]), 1) }

        var new: WslcContainer?
        try wslc("make the container") { WslcCreateContainer(session, settings, &new, $0) }
        let container = WslContainer(handle: new!)
        do {
            try wslc("start the container") { WslcStartContainer(new, WSLC_CONTAINER_START_FLAG_NONE, $0) }
        } catch {
            try? container.stopAndDelete()
            throw error
        }
        return container
    }

    /// Deletes a container that an earlier run of the app left, for example after a crash.
    func deleteContainer(named name: String) throws {
        var old: WslcContainer?
        do {
            try wslc("look for an old container") { message in name.withCString { WslcOpenContainer(session, $0, &old, message) } }
        } catch let failure as WslcFailure where failure.code == WslcFailure.containerNotFound {
            return
        }
        try WslContainer(handle: old!).stopAndDelete()
    }
}
#endif
