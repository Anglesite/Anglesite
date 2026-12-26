import SwiftUI
import AppKit
import AnglesiteCore

/// What the About window says about this copy of the app.
struct AboutInfo: Equatable {
    /// The mineral that the app is named after.
    static let mineralURL = link("https://en.wikipedia.org/wiki/Anglesite")
    static let websiteURL = link("https://anglesite.dwk.io/")

    /// Adds UTM tags, so that the visit statistics of a site show that a visit came from this window.
    /// The tags are the same for everyone and say nothing about the owner or the Mac.
    static func link(_ address: String) -> URL {
        URL(string: address + "?utm_source=anglesite&utm_medium=app&utm_campaign=about")!
    }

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
            system: number(of: ProcessInfo.processInfo.operatingSystemVersion))
    }

    /// "27.2", or "27.2.1" when there is a patch. `operatingSystemVersionString` starts with a word
    /// for "Version" in the owner's language, which doesn't fit after "macOS".
    static func number(of version: OperatingSystemVersion) -> String {
        let number = "\(version.majorVersion).\(version.minorVersion)"
        return version.patchVersion == 0 ? number : "\(number).\(version.patchVersion)"
    }
}

/// Someone who tried Anglesite before its release. The app is public, so a credit holds no private
/// details.
struct BetaTester: Equatable, Identifiable {
    /// Shown as it is written here, in every language.
    var credit: String
    /// Made with ``AboutInfo/link(_:)``, or `nil` for a tester with no link.
    var website: URL?

    var id: String { credit }

    /// In the order in which the window thanks them. Add new testers at the end.
    static let all = [
        BetaTester(credit: "my mother", website: AboutInfo.link("https://pairadocs.farm/")),
    ]
}

/// The About window: the painted mark on its wall, over the facts that the standard panel showed.
/// A click on the mark shows the thanks to the beta testers in place of the facts.
struct AboutView: View {
    static let size = CGSize(width: 400, height: 500)
    /// Where the mark is on `AboutArt`. The wall around it still moves the window.
    static let markFrame = CGRect(x: 80, y: 72, width: 240, height: 220)

    let info: AboutInfo
    let showAcknowledgments: () -> Void
    @State private var showsThanks = false
    @AccessibilityFocusState private var isThanksTitleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            if showsThanks {
                thanks.transition(.opacity)
            } else {
                facts.transition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .textSelection(.enabled)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .bottom)
        .overlay(alignment: .topLeading) { markButton }
        .background {
            // The text above says all that the picture says.
            NeonSign()
                .background(SprayPaint.wall)
        }
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    /// Nothing to see: the mark itself is part of the background.
    private var markButton: some View {
        Button(action: toggleThanks) {
            Color.clear.contentShape(Ellipse())
        }
        .buttonStyle(.plain)
        .frame(width: Self.markFrame.width, height: Self.markFrame.height)
        .offset(x: Self.markFrame.minX, y: Self.markFrame.minY)
        .accessibilityLabel(showsThanks ? Text("Back") : Text("Thanks to Our Beta Testers"))
    }

    private func toggleThanks() {
        withAnimation(reduceMotion ? nil : SprayPaint.lightUp) { showsThanks.toggle() }
        isThanksTitleFocused = showsThanks
    }

    private var thanks: some View {
        VStack(spacing: 6) {
            Text("Thanks to Our Beta Testers")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isThanksTitleFocused)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(BetaTester.all) { tester in
                        if let website = tester.website {
                            Link(destination: website) {
                                Text(verbatim: tester.credit).foregroundStyle(SprayPaint.litBlue)
                            }
                            .textSelection(.disabled)
                        } else {
                            Text(verbatim: tester.credit)
                        }
                    }
                }
                .font(.title3)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            .frame(height: 90)
            Button("Back", action: toggleThanks)
        }
    }

    private var facts: some View {
        VStack(spacing: 6) {
            // An Easter egg: it looks like plain text, but VoiceOver says that it is a link.
            Link(destination: AboutInfo.mineralURL) {
                Text(verbatim: info.name)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .pointerStyle(.default)
            .textSelection(.disabled)   // selectable text would take the click
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint("Opens the Wikipedia article about the mineral")
            Link(destination: AboutInfo.websiteURL) {
                Text(verbatim: AboutInfo.websiteURL.host() ?? "")
                    .foregroundStyle(SprayPaint.litBlue)
            }
            .textSelection(.disabled)
            Text("Version \(info.version) (\(info.build))")
                .font(.body.weight(.medium))
            Text("Phase \(info.phase) · macOS \(info.system)")
                .font(.system(size: NSFont.smallSystemFontSize, design: .monospaced))
                .foregroundStyle(SprayPaint.quietText)
            Button("Acknowledgments", action: showAcknowledgments)
                .padding(.vertical, 8)
            Text(verbatim: info.copyright)
                .font(.caption)
                .foregroundStyle(SprayPaint.quietText)
        }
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
        let window = Self.window ?? makeWindow()
        Self.window = window
        if !window.isVisible {
            // New content each time, so that the window opens with the facts and not with the thanks.
            let content = NSHostingView(rootView: AboutView(info: .current, showAcknowledgments: acknowledgments))
            content.safeAreaRegions = []   // the picture goes up behind the close button
            window.contentView = content
        }
        window.makeKeyAndOrderFront(nil)
    }

    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: AboutView.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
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
