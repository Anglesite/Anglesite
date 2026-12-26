import SwiftUI
import AppKit
import AnglesiteCore

/// What the About window says about this copy of the app.
struct AboutInfo: Equatable {
    var name = BuildInfo.appName
    var version: String
    var build: String
    var phase = BuildInfo.phase
    var system: String
    var copyright: String

    init(infoDictionary: [String: Any], system: String) {
        version = infoDictionary["CFBundleShortVersionString"] as? String ?? ""
        build = infoDictionary["CFBundleVersion"] as? String ?? ""
        copyright = infoDictionary["NSHumanReadableCopyright"] as? String ?? ""
        self.system = system
    }

    static var current: AboutInfo {
        AboutInfo(
            infoDictionary: Bundle.main.infoDictionary ?? [:],
            system: ProcessInfo.processInfo.operatingSystemVersionString)
    }
}

/// The About window: the painted mark on its wall, over the facts that the standard panel showed.
struct AboutView: View {
    static let size = CGSize(width: 400, height: 500)

    let info: AboutInfo
    let showAcknowledgments: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Text(verbatim: info.name)
                .font(.system(size: 30, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("Version \(info.version) (\(info.build))")
                .font(.body.weight(.medium))
            Text("Phase \(info.phase) · macOS \(info.system)")
                .font(.system(size: NSFont.smallSystemFontSize, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
            Button("Acknowledgments", action: showAcknowledgments)
                .padding(.vertical, 8)
            Text(verbatim: info.copyright)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .textSelection(.enabled)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .bottom)
        .background {
            // The text above says all that the picture says.
            Image(decorative: "AboutArt")
                .resizable()
                .scaledToFill()
                .background(SprayPaint.wall)
        }
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}

/// Shows ``AboutView`` in one window, which later calls bring back to the front.
///
/// An `NSWindow` and not a SwiftUI `Window` scene: a scene comes back at the next launch and adds
/// itself to the Window menu, and the standard About panel does neither.
@MainActor
enum AboutWindow {
    private static var window: NSWindow?

    static func show(acknowledgments: @escaping () -> Void) {
        let window = Self.window ?? makeWindow(acknowledgments: acknowledgments)
        Self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    private static func makeWindow(acknowledgments: @escaping () -> Void) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: AboutView.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        let content = NSHostingView(rootView: AboutView(info: .current, showAcknowledgments: acknowledgments))
        content.safeAreaRegions = []   // the picture goes up behind the close button
        window.contentView = content
        // The title is hidden, but VoiceOver and Mission Control still read it.
        window.title = String(localized: "About Anglesite")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.isRestorable = false
        window.center()
        return window
    }
}
