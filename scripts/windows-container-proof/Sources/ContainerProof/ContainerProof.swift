import CWslc
import Foundation
import FoundationNetworking
import WinSDK

/// Paths and commands in the container. They are the same as in `PodmanContainerControl`, with two
/// changes that a second open needs, because there the copy of the site is not new.
enum Guest {
    static let share = "/run/anglesite-source"
    static let workspace = "/workspace"
    static let site = "/workspace/site"
    static let preview: UInt16 = 4321
    static let editor: UInt16 = 4399
    static let hosts = #"printf '127.0.0.1\tlocalhost\n::1\tlocalhost\n' > /etc/hosts"#
    /// `anglesite-hydrate` installs all packages again when they are there already: it starts esbuild with
    /// Node, and esbuild's own install has put a Linux program in that file. So call it only when the
    /// lockfile changed.
    private static let packages = "cd \(site) && { cmp -s package-lock.json node_modules/.proof-lock "
        + "|| { /usr/local/bin/anglesite-hydrate \(site) && cp package-lock.json node_modules/.proof-lock; }; }"
    /// `--ignore-lock`: a virtual machine that stops leaves Astro's lock file, and Astro then finds
    /// another process with the same number and does not start.
    static let astro = "\(packages) && npx astro dev --ignore-lock --port \(preview) --host 0.0.0.0"
    static let mcp = "ANGLESITE_MCP_TRANSPORT=http ANGLESITE_MCP_HOST=0.0.0.0 ANGLESITE_MCP_PORT=\(editor) "
        + "ANGLESITE_PROJECT_ROOT=\(site) node /usr/local/lib/anglesite-mcp/server/index.mjs"
}

@main
enum ContainerProof {
    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        // The API is COM, and wants each thread that calls it in the multithreaded apartment. A window
        // wants the opposite, so an app must call the API from a thread of its own.
        _ = CoInitializeEx(nil, DWORD(COINIT_MULTITHREADED.rawValue))
        do {
            let arguments = CommandLine.arguments.dropFirst()
            switch arguments.first {
            case "make-site" where arguments.count == 6:
                let values = Array(arguments)
                try TestSite.make(
                    template: URL(filePath: values[1]), at: URL(filePath: values[2]),
                    posts: Int(values[3])!, photos: Int(values[4])!, photoBytes: Int(values[5])!)
            case "measure" where arguments.count == 4:
                let values = Array(arguments)
                try Measurement(site: URL(filePath: values[1]), storage: URL(filePath: values[2]), image: values[3]).run()
            default:
                throw ProofError(description: """
                    container-proof make-site <template> <site> <posts> <photos> <bytes per photo>
                    container-proof measure <site> <storage folder> <image>
                    """)
            }
        } catch {
            print("FAILED: \(error)")
            exit(1)
        }
    }
}

/// Opens the site two times, as the app would, and changes posts in between.
final class Measurement {
    private let site: URL
    private let storage: URL
    private let image: String
    private let clock = ContinuousClock()
    private let volume = "site"

    init(site: URL, storage: URL, image: String) {
        (self.site, self.storage, self.image) = (site, storage, image)
    }

    func run() throws {
        var version = WslcVersion()
        try wslc("version") { _ in WslcGetVersion(&version) }
        report("WSL", "\(version.major).\(version.minor).\(version.revision)")
        var missing = WSLC_COMPONENT_FLAG_NONE
        try wslc("missing parts") { _ in WslcGetMissingComponents(&missing) }
        report("Missing parts", "\(missing.rawValue)")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)

        let freeBefore = freeMemoryMB()
        let begin = clock.now
        var session = try Session(name: "anglesite-proof", storage: storage, cpus: 4, memoryMB: 4096)
        report("Start the virtual machine, first time", begin)
        let pull = clock.now
        try session.pull(image)
        report("Get the container image", pull)

        let first = clock.now
        try session.createVolume(volume, gigabytes: 64)
        var container = try start(session)
        let copy = clock.now
        // The share belongs to another user than root, and git refuses such a repository.
        try container.run("git config --global --add safe.directory '*' && git clone -q \(Guest.share) \(Guest.site)")
        report("Copy the site into the container", copy)
        try servePages(container)
        report("FIRST OPEN, without the image", first, limit: 300)
        try checkPages()
        try edits(container)
        try memory(container, freeBefore)
        try container.stopAndDelete()
        try session.terminate()
        report("Disk file on Windows", "\(try storageMB()) MB")

        let second = clock.now
        session = try Session(name: "anglesite-proof", storage: storage, cpus: 4, memoryMB: 4096)
        report("Start the virtual machine, second time", second)
        container = try start(session)
        try servePages(container)
        report("SECOND OPEN", second, limit: 30)
        try checkPages()
        try edits(container)
        try memory(container, freeBefore)
        try container.stopAndDelete()
        try session.terminate()
    }

    private func start(_ session: Session) throws -> Container {
        let begin = clock.now
        let container = try session.startContainer(
            image: image, name: "site", source: site, volume: volume, ports: [Guest.preview, Guest.editor])
        try container.run(Guest.hosts)
        report("Start the container", begin)
        return container
    }

    private func servePages(_ container: Container) throws {
        let begin = clock.now
        let astro = try container.spawn(Guest.astro, echo: "astro")
        let mcp = try container.spawn(Guest.mcp, echo: "mcp")
        // The app calls the preview ready when the first page comes.
        while fetch("/", seconds: 120)?.status != 200 {
            if let code = astro.exitCode { throw ProofError(description: "astro ended with \(code): \(astro.text)") }
            guard begin.duration(to: clock.now) < .seconds(900) else { throw ProofError(description: "no page in 15 minutes") }
            Thread.sleep(forTimeInterval: 0.1)
        }
        report("Packages, Astro and the home page", begin)
        // Any answer shows that the port works. The MCP server refuses a plain GET.
        while fetch("/mcp", port: Guest.editor, seconds: 5) == nil {
            if let code = mcp.exitCode { throw ProofError(description: "the MCP server ended with \(code): \(mcp.text)") }
            guard begin.duration(to: clock.now) < .seconds(960) else { throw ProofError(description: "no answer from the MCP server") }
            Thread.sleep(forTimeInterval: 0.1)
        }
        report("MCP server answers on 127.0.0.1", "yes")
    }

    private func checkPages() throws {
        for (name, path) in [
            ("The list of posts", "/blog/"), ("A post", TestSite.postPath(7)), ("The same post again", TestSite.postPath(7)),
            ("A photo", "/images/photos/photo-7.jpg"),
        ] {
            let begin = clock.now
            guard let page = fetch(path, seconds: 120), page.status == 200 else {
                throw ProofError(description: "\(path) did not open")
            }
            report("\(name) (\(page.bytes.count / 1024) KB)", begin)
        }
    }

    /// Changes posts on Windows, copies each into the container as `HostSourceSync` does, and waits
    /// for the new text on the page.
    private func edits(_ container: Container) throws {
        var times: [Duration] = []
        var copies: [Duration] = []
        for number in stride(from: 100, to: 1900, by: 200) {
            let path = TestSite.postPath(number)
            guard fetch(path, seconds: 120)?.status == 200 else { throw ProofError(description: "\(path) did not open") }
            let mark = "edit-\(UInt32.random(in: .min ... .max))"
            let file = site.appending(path: TestSite.postFile(number))
            let text = try String(contentsOf: file, encoding: .utf8) + "\n\(mark)\n"

            let begin = clock.now
            try Data(text.utf8).write(to: file)
            try container.run("cp \(Guest.share)/\(TestSite.postFile(number)) \(Guest.site)/\(TestSite.postFile(number))")
            let copied = begin.duration(to: clock.now)
            while fetch(path, seconds: 30).map({ !String(decoding: $0.bytes, as: UTF8.self).contains(mark) }) ?? true {
                guard begin.duration(to: clock.now) < .seconds(60) else {
                    throw ProofError(description: "the change in \(path) did not show in 60 s")
                }
                // Not more often: each request is work for Astro, and slows the change itself.
                Thread.sleep(forTimeInterval: 0.1)
            }
            times.append(begin.duration(to: clock.now))
            copies.append(copied)
            print("  edit of post \(number): in the container after \(seconds(copied)), on the page after \(seconds(times.last!))")
        }
        times.sort()
        copies.sort()
        // The rest of the time is Astro's own: it reads the post, and then makes the page again.
        report("An edit in the container, middle of \(copies.count)", value: copies[copies.count / 2])
        report("AN EDIT ON THE PAGE, middle of \(times.count)", value: times[times.count / 2], limit: 2)
        report("AN EDIT ON THE PAGE, slowest of \(times.count)", value: times.last!, limit: 2)
    }

    private func memory(_ container: Container, _ freeBefore: UInt64) throws {
        let used = try container.run("awk '/^MemTotal/{t=$2} /^MemAvailable/{a=$2} END{print int((t-a)/1024)}' /proc/meminfo")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        report("Memory in use in Linux", "\(used) MB")
        report("Memory that Windows gave away", "\(Int64(freeBefore) - Int64(freeMemoryMB())) MB")
    }

    private func storageMB() throws -> Int {
        var total = 0
        for case let file as URL in FileManager.default.enumerator(at: storage, includingPropertiesForKeys: nil)! {
            // The size in the folder's list can be an old one while a disk file grows, so open the file.
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            let size = (attributes[.size] as? Int ?? 0) >> 20
            print("  \(file.lastPathComponent): \(size) MB")
            total += size
        }
        return total
    }

    private func freeMemoryMB() -> UInt64 {
        var status = MEMORYSTATUSEX()
        status.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        return GlobalMemoryStatusEx(&status) ? status.ullAvailPhys >> 20 : 0
    }

    // MARK: - Pages

    private func fetch(_ path: String, port: UInt16 = Guest.preview, seconds: Double) -> (status: Int, bytes: Data)? {
        final class Box: @unchecked Sendable { var value: (status: Int, bytes: Data)? }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.timeoutInterval = seconds
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if let data, let response = response as? HTTPURLResponse { box.value = (response.statusCode, data) }
            done.signal()
        }.resume()
        done.wait()
        return box.value
    }

    // MARK: - Results

    private func seconds(_ duration: Duration) -> String {
        duration.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 2)))
    }

    private func report(_ name: String, _ begin: ContinuousClock.Instant, limit: Int? = nil) {
        report(name, value: begin.duration(to: clock.now), limit: limit)
    }

    private func report(_ name: String, value: Duration, limit: Int? = nil) {
        let verdict = limit.map { value < .seconds($0) ? ", less than \($0) s: GOOD" : ", NOT less than \($0) s: BAD" } ?? ""
        report(name, seconds(value) + verdict)
    }

    private func report(_ name: String, _ value: String) { print("RESULT | \(name) | \(value) |") }
}
