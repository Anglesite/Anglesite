import Testing
@testable import AnglesiteCore

/// #2306: the scan reports where a matched value is, with the value masked. The app must read
/// the new field, and still read scan output that has none.
@Suite("PreDeployCheck finding locations (#2306)")
struct PreDeployCheckLocationTests {
    @Test("a finding's location decodes")
    func locationDecodes() {
        let json = """
        {"version": 1, "ok": false, "failures": [
          {"severity": "error", "category": "pii-email", "message": "Possible email found",
           "file": "dist/contact/index.html",
           "location": {"line": 3, "column": 15, "excerpt": "jo…om"}}
        ], "warnings": []}
        """
        guard case .blocked(let failures, _) = PreDeployCheck.parse(output: json, exitCode: 1) else {
            Issue.record("expected .blocked")
            return
        }
        #expect(failures.first?.location == .init(line: 3, column: 15, excerpt: "jo…om"))
    }

    @Test("a finding without a location still decodes")
    func missingLocationDecodes() {
        let json = """
        {"version": 1, "ok": false, "failures": [
          {"severity": "error", "category": "csp-misconfigured", "message": "No dist/_headers", "file": "_headers"}
        ], "warnings": []}
        """
        guard case .blocked(let failures, _) = PreDeployCheck.parse(output: json, exitCode: 1) else {
            Issue.record("expected .blocked")
            return
        }
        #expect(failures.count == 1)
        #expect(failures.first?.location == nil)
    }

    @Test("the details line names the file, position and masked excerpt")
    func detailLine() {
        let location = PreDeployCheck.Location(line: 3, column: 15, excerpt: "jo…om")
        #expect(location.detailLine(file: "dist/contact/index.html") == "dist/contact/index.html:3:15 (jo…om)")
        #expect(location.detailLine(file: nil) == "line 3:15 (jo…om)")
    }
}
