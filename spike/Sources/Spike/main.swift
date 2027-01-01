import CWslc
import Foundation
import WinSDK

enum LogCenter { enum Stream: Hashable, Sendable { case stdout, stderr } }
struct ContainerExecResult: Sendable { var exitCode: Int32; var stdout: String; var stderr: String }
enum LocalContainerError: Error { case bootFailed(String) }

setvbuf(stdout, nil, _IONBF, 0)
let work = URL(filePath: CommandLine.arguments[1]), image = CommandLine.arguments[2]
let clock = ContinuousClock()
@discardableResult func timed<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
    let begin = clock.now
    defer { print("TIME \(name): \(begin.duration(to: clock.now))") }
    return try work()
}
print("missing", try WslMachine.missingParts())
let machine = try timed("machine") { try WslMachine(name: "Spike", storage: work.appending(path: "storage"), processors: 4, memoryMB: 4096) }
// An old image, and its deletion.
print("images", try machine.images())
do { try timed("small image") { try machine.pull("public.ecr.aws/docker/library/busybox:1.37") { _, _ in true } } } catch { print("busybox:", error) }
let old = try machine.images()
print("images", old)
for id in old { do { try machine.deleteImage(id); print("deleted", id) } catch { print("delete:", error) } }
print("images", try machine.images())
do { _ = try timed("cancelled pull") { try machine.pull(image) { _, _ in false } } } catch { print("cancelled pull:", error) }
try timed("pull") { try machine.pull(image) { _, _ in true } }

try machine.createDisk("site", gigabytes: 64)
do { try machine.createDisk("site", gigabytes: 64) } catch { print("second disk:", error) }
do { try machine.deleteContainer(named: "nope") } catch { print("no container:", error) }
let settings = WslMachine.ContainerSettings(name: "site", image: image, share: (work.appending(path: "site"), "/run/source"), disk: ("site", "/workspace"), ports: [(45321, 4321)])
var wrong = settings; wrong.disk.name = "nope"; wrong.name = "wrong"
do { try machine.startContainer(wrong).stopAndDelete(); print("a missing disk is no failure") } catch { print("missing disk:", error) }
let container = try machine.startContainer(settings)

func wait(_ process: GuestProcess, seconds: Double) -> Int32? {
    let end = Date.now + seconds
    while process.exitCode == nil, Date.now < end { Thread.sleep(forTimeInterval: 0.05) }
    return process.exitCode
}
@discardableResult func run(_ command: String, seconds: Double = 300) throws -> Int32? {
    let process = try container.start(["sh", "-c", command], keepsOutput: false) { line, _ in print("  | \(line)") }
    return wait(process, seconds: seconds)
}
for (name, signal) in [("TERM", WSLC_SIGNAL_SIGTERM), ("KILL", WSLC_SIGNAL_SIGKILL)] {
    for argv in [["sleep", "30"], ["sh", "-c", "sleep 30; echo end"]] {
        let process = try container.start(argv, keepsOutput: false) { line, _ in print("  > \(line)") }
        Thread.sleep(forTimeInterval: 1)
        var pid: UInt32 = 0
        let gotPid = WslcGetProcessPid(process.handle!, &pid)
        try run("ps -eo pid,ppid,pgid,sid,args 2>/dev/null | grep -v ps || for p in /proc/[0-9]*; do echo $p $(tr '\\0' ' ' < $p/cmdline); done")
        let result = WslcSignalProcess(process.handle!, signal)
        print("\(name) \(argv): pid \(pid) (\(gotPid)), result 0x\(String(UInt32(bitPattern: result), radix: 16)), exit \(String(describing: wait(process, seconds: 3)))")
        var state = WSLC_PROCESS_STATE_UNKNOWN
        _ = WslcGetProcessState(process.handle!, &state)
        print("state", state.rawValue)
    }
}
// Input through pipes.
let input = try container.start(["sh", "-c", "while read l; do echo got $l; done; echo over"], keepsOutput: false, takesInput: true) { line, _ in print("  < \(line)") }
try input.write(Data("one\ntwo\n".utf8)); Thread.sleep(forTimeInterval: 1)
print("input kill 0x\(String(UInt32(bitPattern: WslcSignalProcess(input.handle!, WSLC_SIGNAL_SIGKILL)), radix: 16)) exit \(String(describing: wait(input, seconds: 3)))")

// Why a fetch from the share takes ten seconds.
let git = "export HOME=/root; cd /workspace/site; git config --global --add safe.directory '*'; "
try timed("clone") { try run("git config --global --add safe.directory '*'; git clone -q /run/source /workspace/site") }
try timed("fetch, nothing new") { try run(git + "GIT_TRACE2_PERF=1 git fetch -q origin 2>&1 | grep -E 'region_leave|child_exit|atexit|data' | cut -c40-220") }
func commit(_ n: Int) throws {
    let process = Process()
    process.executableURL = URL(filePath: #"C:\Program Files\Git\bin\sh.exe"#)
    process.arguments = ["-c", "echo \(n) >> text.txt && git commit -qam change"]
    process.currentDirectoryURL = work.appending(path: "site")
    try process.run(); process.waitUntilExit()
}
try commit(1)
try timed("fetch, one commit") { try run(git + "GIT_TRACE2_PERF=1 git fetch -q origin 2>&1 | grep -E 'region_leave|child_exit|atexit|data' | cut -c40-220") }
try commit(2)
try timed("pull") { try run(git + "GIT_TRACE2_PERF=1 git pull -q --ff-only 2>&1 | grep -E 'region_leave|child_exit|atexit' | cut -c40-220") }
try timed("ls of the objects") { try run("find /run/source/.git/objects -type f | wc -l") }
try timed("status") { try run(git + "git status --porcelain | head -3") }
try container.stopAndDelete()
try machine.stop()
