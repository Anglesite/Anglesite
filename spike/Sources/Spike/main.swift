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
try timed("pull") { try machine.pull(image) { _, _ in true } }
try machine.createDisk("site", gigabytes: 64)
let settings = WslMachine.ContainerSettings(name: "site", image: image, share: (work.appending(path: "site"), "/run/source"), disk: ("site", "/workspace"), ports: [(45321, 4321)])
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
// Why a fetch from the share takes ten seconds.

func host(_ command: String) throws {
    print("host: \(command)")
    let process = Process()
    process.executableURL = URL(filePath: #"C:\Program Files\Git\bin\sh.exe"#)
    process.arguments = ["-c", command]
    process.currentDirectoryURL = work.appending(path: "site")
    try timed("host") { try process.run(); process.waitUntilExit() }
}
let git = "export HOME=/root; cd /workspace/site; "
let trace = "GIT_TRACE2_PERF=1 git fetch -q origin 2>&1 | grep -E 'region_leave|child_exit|atexit|data|start' | cut -c25-220"
func fetches(_ name: String) throws {
    try timed("\(name): fetch 1") { try run(git + trace) }
    try timed("\(name): fetch 2") { try run(git + "git fetch -q origin") }
    try timed("\(name): merge") { try run(git + "git merge -q --ff-only @{u}") }
}
try host("git count-objects -v")
try timed("clone") { try run("export HOME=/root; git config --global --add safe.directory '*'; git clone -q /run/source /workspace/site") }
try run(git + "git --version; git count-objects -v; df -h /workspace; mount | grep -E 'source|workspace'; nproc; cat /proc/meminfo | head -3")
try fetches("loose")
try host("echo 1 >> text.txt && GIT_TRACE=1 git commit -qam change; git count-objects -v")
try fetches("after a commit")
try run(git + "git count-objects -v")
try host("git clone -q --shared --no-checkout . ../other; cd ../other; git config user.name t; git config user.email t@example.invalid; git reset -q; git checkout -q -- text.txt; echo 2 >> text.txt; git commit -q -m more -- text.txt; cd ../site; GIT_TRACE=1 git pull -q --ff-only ../other main; git count-objects -v")
try fetches("after a pull")
try host("git gc -q; git count-objects -v; ls -l .git/objects/pack; echo 3 >> text.txt; git commit -qam change")
try fetches("one pack")
try run("git config --global core.packedGitWindowSize 1m")
try fetches("one pack, small window")
try timed("read the pack") { try run("cat /run/source/.git/objects/pack/*.pack | wc -c") }
try fetches("one pack in memory")
try run("git config --global --unset core.packedGitWindowSize")
try fetches("one pack in memory, big window")
try container.stopAndDelete()
try machine.stop()
