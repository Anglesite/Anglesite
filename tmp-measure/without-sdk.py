"""Swap the MCP SDK for the empty stand-in in tmp-measure/MCPStub (measurement only, #2552)."""
import re
p = "Package.swift"
s = open(p).read()
s, n = re.subn(r'\.product\(name: "MCP", package: "swift-sdk"\)', '"MCP"', s)
assert n >= 1
s, n = re.subn(r'packageDependencies\.append\(\s*\.package\(url: "https://github\.com/modelcontextprotocol/swift-sdk\.git"[^\n]*\n\)\n', '', s)
assert n == 1
a = 'var packageTargets: [Target] = [\n'
assert s.count(a) == 1
s = s.replace(a, a + '    .target(name: "MCP", dependencies: [.product(name: "Logging", package: "swift-log")], path: "tmp-measure/MCPStub"),\n')
open(p, "w").write(s)
