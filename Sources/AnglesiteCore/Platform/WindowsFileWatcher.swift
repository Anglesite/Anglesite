#if os(Windows)
import Foundation
import Synchronization
import WinSDK

/// The `SiteFileWatching` of Windows, with `ReadDirectoryChangesExW`.
///
/// One call watches the whole tree. Windows collects the changes between two calls, so none is
/// missed, and says so when there were too many for its memory. Like the watchers of macOS and
/// Linux, this one collects changes for 0.3 seconds. And like the one of Linux, it reports a folder
/// that appears, goes or gets another name as ``FileChangeBatch/needsFullRescan``, and leaves out
/// what is in a folder that the index skips.
public final class WindowsFileWatcher: SiteFileWatching, Sendable {
    /// A call to Windows that failed.
    public struct Failure: Error, Equatable {
        /// The function that failed.
        public let call: String
        /// What `GetLastError` gave.
        public let code: UInt32
    }

    /// The thread that watches, seen from the outside.
    private struct Watch: @unchecked Sendable {
        let stop: HANDLE
        let ended: DispatchSemaphore
    }

    private let watch = Mutex<Watch?>(nil)

    /// Creates a watcher that watches nothing until ``start(root:onBatch:)``.
    public init() {}

    deinit { stop() }

    /// Starts to watch `root`. Windows has the watch when this returns, so a change made straight
    /// after is not missed. A second call starts again with the new `root`.
    public func start(root: URL, onBatch: @escaping @Sendable (FileChangeBatch) -> Void) throws {
        stop()
        let path = root.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? root.path }
        let folder = path.withCString(encodedAs: UTF16.self) {
            CreateFileW(
                $0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OVERLAPPED), nil)
        }
        guard let folder, folder != INVALID_HANDLE_VALUE else {
            throw Failure(call: "CreateFileW", code: GetLastError())
        }
        guard let stop = CreateEventW(nil, true, false, nil), let changed = CreateEventW(nil, true, false, nil) else {
            let code = GetLastError()
            CloseHandle(folder)
            throw Failure(call: "CreateEventW", code: code)
        }

        let new = Watch(stop: stop, ended: DispatchSemaphore(value: 0))
        let reader = Reader(folder: folder, changed: changed, stop: stop, root: root, onBatch: onBatch)
        let started = DispatchSemaphore(value: 0)
        let failure = Mutex<Failure?>(nil)
        // Windows ends a read when the thread that started it ends, so one thread does it all.
        let thread = Thread {
            if reader.read() {
                started.signal()
                reader.run()
            } else {
                failure.withLock { $0 = Failure(call: "ReadDirectoryChangesExW", code: GetLastError()) }
                started.signal()
            }
            reader.close()
            new.ended.signal()
        }
        thread.name = "io.dwk.anglesite.windowsfilewatcher"
        thread.start()
        started.wait()
        watch.withLock { $0 = new }
        if let failure = failure.withLock({ $0 }) {
            self.stop()
            throw failure
        }
    }

    /// Stops, and waits for a batch that is on its way. Don't call it from `onBatch`.
    public func stop() {
        let old = watch.withLock { watch in
            defer { watch = nil }
            return watch
        }
        guard let old else { return }
        SetEvent(old.stop)
        old.ended.wait()
        CloseHandle(old.stop)
    }
}

/// The state of the thread that watches. Only that thread uses it after it starts.
private final class Reader: @unchecked Sendable {
    private let folder: HANDLE, changed: HANDLE, stop: HANDLE
    private let root: URL
    private let onBatch: @Sendable (FileChangeBatch) -> Void
    /// 64 KB is the most that Windows allows for a folder on a network.
    private let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
    private let overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)

    private var paths: Set<URL> = []
    private var needsFullRescan = false
    /// When to report what is in `paths`.
    private var due: ContinuousClock.Instant?

    init(
        folder: HANDLE, changed: HANDLE, stop: HANDLE, root: URL,
        onBatch: @escaping @Sendable (FileChangeBatch) -> Void
    ) {
        (self.folder, self.changed, self.stop, self.root, self.onBatch) = (folder, changed, stop, root, onBatch)
    }

    /// Asks Windows for the next changes.
    func read() -> Bool {
        overlapped.initialize(to: OVERLAPPED())
        overlapped.pointee.hEvent = changed
        ResetEvent(changed)
        let kinds = FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME | FILE_NOTIFY_CHANGE_SIZE
            | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_CREATION
        return ReadDirectoryChangesExW(
            folder, buffer.baseAddress, DWORD(buffer.count), true, DWORD(kinds), nil, overlapped, nil,
            ReadDirectoryNotifyExtendedInformation)
    }

    /// Reports changes until `stop`, or until Windows can't watch the folder any more.
    func run() {
        let events: [HANDLE?] = [stop, changed]
        while true {
            switch WaitForMultipleObjects(DWORD(events.count), events, false, timeout) {
            case DWORD(WAIT_OBJECT_0):
                CancelIoEx(folder, overlapped)
                var count: DWORD = 0
                GetOverlappedResult(folder, overlapped, &count, true)
                return
            case DWORD(WAIT_TIMEOUT):
                report()
            default:
                var count: DWORD = 0
                let changes = GetOverlappedResult(folder, overlapped, &count, false)
                // No bytes: there were too many changes to list.
                if changes, count > 0 { collect() } else { needsFullRescan = true }
                if needsFullRescan || !paths.isEmpty { due = due ?? .now + .milliseconds(300) }
                // Too many changes is not the end. Any other failure is: the folder is gone.
                let canGoOn = changes || GetLastError() == DWORD(ERROR_NOTIFY_ENUM_DIR)
                if !canGoOn || !read() {
                    needsFullRescan = true
                    return report()
                }
            }
        }
    }

    func close() {
        CloseHandle(folder)
        CloseHandle(changed)
        buffer.deallocate()
        overlapped.deallocate()
    }

    private var timeout: DWORD {
        guard let due else { return INFINITE }
        let left = (due - .now).components
        return left.seconds < 0 ? 0 : DWORD(max(0, left.seconds * 1000 + left.attoseconds / 1_000_000_000_000_000))
    }

    private func report() {
        let batch = FileChangeBatch(paths: Array(paths), needsFullRescan: needsFullRescan)
        (paths, needsFullRescan, due) = ([], false, nil)
        onBatch(batch)
    }

    /// Reads the list of changes in `buffer`.
    private func collect() {
        typealias Change = FILE_NOTIFY_EXTENDED_INFORMATION
        var next = buffer.baseAddress!
        while true {
            let change = next.assumingMemoryBound(to: Change.self)
            let name = UnsafeBufferPointer(
                start: (next + MemoryLayout<Change>.offset(of: \.FileName)!).assumingMemoryBound(to: WCHAR.self),
                count: Int(change.pointee.FileNameLength) / MemoryLayout<WCHAR>.size)
            let path = String(decoding: name, as: UTF16.self).replacingOccurrences(of: "\\", with: "/")
            if !SiteIndexPaths.isSkipped(relativePath: path) {
                if change.pointee.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 {
                    paths.insert(root.appendingPathComponent(path, isDirectory: false))
                } else if change.pointee.Action != DWORD(FILE_ACTION_MODIFIED) {
                    // A folder is also "modified" when a file in it is, which Windows lists itself.
                    needsFullRescan = true
                }
            }
            if change.pointee.NextEntryOffset == 0 { return }
            next += Int(change.pointee.NextEntryOffset)
        }
    }
}
#endif
