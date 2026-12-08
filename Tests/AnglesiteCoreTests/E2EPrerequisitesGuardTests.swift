import Testing
import Foundation
import AnglesiteTestSupport

/// The plugin-backed E2E suites skip (via `.enabled(if: E2EPrerequisites.prerequisitesMet)`) when
/// the sidecar checkout or Node is missing, which is right for a developer without a sibling
/// checkout. But when `ANGLESITE_PLUGIN_PATH` is set explicitly (CI's `build-test` lane), a skip
/// means the gate and the sidecar disagree, e.g. the sidecar renamed a boot-critical dependency
/// (`@modelcontextprotocol/sdk` → `/server` + `/node` in v1.14.0) and every gated test went
/// quietly green. This test turns that into a failure.
struct E2EPrerequisitesGuardTests {
    static var explicitPluginPath: String? {
        ProcessInfo.processInfo.environment["ANGLESITE_PLUGIN_PATH"].flatMap { $0.isEmpty ? nil : $0 }
    }

    @Test(
        "An explicit ANGLESITE_PLUGIN_PATH satisfies the E2E prerequisites",
        .enabled(if: explicitPluginPath != nil, "ANGLESITE_PLUGIN_PATH not set; E2E suites may skip")
    )
    func explicitPluginPathIsUsable() {
        let path = Self.explicitPluginPath ?? ""
        #expect(
            E2EPrerequisites.locateSiblingPlugin() != nil,
            """
            ANGLESITE_PLUGIN_PATH=\(path) is set, but E2EPrerequisites.locateSiblingPlugin() rejects it, \
            so every plugin-backed E2E test would skip. Check that server/index.mjs exists and that \
            node_modules has sharp plus the MCP SDK (@modelcontextprotocol/server + /node, or the older \
            @modelcontextprotocol/sdk). If the sidecar renamed a dependency, update E2EPrerequisites.
            """
        )
        #expect(
            E2EPrerequisites.locateNode() != nil,
            "ANGLESITE_PLUGIN_PATH is set, but no Node binary was found (NODE_BINARY, common paths, nvm)."
        )
    }
}
