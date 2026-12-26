// Sources/AnglesiteIntents/SiriReadinessIntentProbes.swift
import AnglesiteCore
import AppIntents  // load-bearing: AnglesiteShortcuts.appShortcuts default-arg resolves [AppShortcut]

/// Confirms Anglesite's App Shortcuts are registered (the surface Siri/Spotlight enumerate).
/// Count is injectable; the default reads the live provider.
public struct AppIntentsRegistrationProbe: ReadinessProbe {
    /// Stable finding id (`ReadinessProbe` requirement) — keyed, not display text, so UI can
    /// track a finding across runs.
    public let id = "intents.registration"
    /// Human-facing row title shown in the readiness report.
    public let title = "App Intents & Shortcuts"
    /// `nil` means "read the live count at `check()` time". Resolving it lazily (rather than as a
    /// default argument) avoids reading the provider at struct-construction time, which can run
    /// before `AppDependencyManager` finishes wiring App Intents. `AnglesiteShortcuts.appShortcuts`
    /// is a static `@AppShortcutsBuilder` literal, so the live count is environment-independent.
    private let shortcutCount: Int?

    /// Pass a count to pin the probe's input in tests; the `nil` default defers to the live
    /// ``AnglesiteShortcuts`` provider at check time (see `shortcutCount` for why lazily).
    public init(shortcutCount: Int? = nil) {
        self.shortcutCount = shortcutCount
    }

    /// `.ok` when at least one App Shortcut is registered; `.warning` (with a relaunch
    /// remediation) when none are — an empty provider means Siri/Spotlight can't discover
    /// Anglesite at all.
    public func check() async -> ReadinessFinding {
        let shortcutCount = self.shortcutCount ?? AnglesiteShortcuts.appShortcuts.count
        if shortcutCount > 0 {
            return ReadinessFinding(id: id, title: title, level: .ok,
                detail: "\(shortcutCount) Anglesite shortcuts are registered for Siri and Spotlight.")
        }
        return ReadinessFinding(id: id, title: title, level: .warning,
            detail: "No Anglesite shortcuts are registered.",
            remediation: "Relaunch Anglesite so the system re-registers its App Shortcuts.")
    }
}

/// Reports the View Annotations (the onscreen-awareness path that lets Siri act on the site you're
/// viewing). Every build has them, so this finding is always `.ok`.
public struct ViewAnnotationsProbe: ReadinessProbe {
    /// Stable finding id (`ReadinessProbe` requirement).
    public let id = "view.annotations"
    /// Human-facing row title shown in the readiness report.
    public let title = "Onscreen awareness (View Annotations)"

    /// Creates the probe. It holds no state.
    public init() {}

    /// Always `.ok`.
    public func check() async -> ReadinessFinding {
        ReadinessFinding(id: id, title: title, level: .ok,
            detail: "Site windows publish an entity identifier, so Siri can act on the site you're viewing.")
    }
}

/// Reports whether Anglesite's tools are exposed to the system-wide MCP bridge. Unbuilt today
/// (Phase D, #135) — defaults to `.unsupported`; flips to a real check when #164/#101 land.
public struct SystemMCPBridgeProbe: ReadinessProbe {
    /// Stable finding id (`ReadinessProbe` requirement).
    public let id = "mcp.bridge"
    /// Human-facing row title shown in the readiness report.
    public let title = "System-wide MCP bridge"
    private let registered: Bool

    // TODO(#135): replace the `false` default with a live system-MCP-bridge registration check
    // once Phase D lands (#164/#101). Until then this probe truthfully reports `.unsupported`.
    /// The `false` default is honest, not a stub-smell: system-MCP exposure is unbuilt (Phase D,
    /// #135), so production constructs an always-`.unsupported` probe by design.
    public init(registered: Bool = false) {
        self.registered = registered
    }

    /// `.ok` when tools are registered with the bridge; `.unsupported` otherwise. Uses
    /// `.unsupported` rather than `.warning` because there is nothing the user can do about it.
    public func check() async -> ReadinessFinding {
        if registered {
            return ReadinessFinding(id: id, title: title, level: .ok,
                detail: "Anglesite's tools are exposed to the system MCP bridge for external agents.")
        }
        return ReadinessFinding(id: id, title: title, level: .unsupported,
            detail: "System-wide MCP exposure is not available in this build (Phase D, #135).")
    }
}
