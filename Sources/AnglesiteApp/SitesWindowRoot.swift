import SwiftUI
import AnglesiteIntents

/// Root content for the "Sites" window. Wraps `SitesLauncherView` and bridges
/// `WindowRouter` requests that waited for a window, as at launch, to `openWindow(value:)`. Holding
/// the router as observed `@State` guarantees `.onChange` re-evaluates when `requested` is set.
struct SitesWindowRoot: View {
    let openWindow: OpenWindowAction
    @State private var router = WindowRouter.shared

    var body: some View {
        SitesLauncherView()
            // `initial`: a request can be older than this window, at a launch or when it was closed.
            .onChange(of: router.requested, initial: true) { _, newValue in
                guard let id = newValue else { return }
                openWindow(value: id)   // WindowGroup(for: String.self) focuses or opens the site
                router.requested = nil
            }
            .onAppear {
                // Stash a launcher-opener for AppKit callers (Dock menu, #522). OpenWindowAction
                // is scene-independent, so this stays valid after the launcher closes.
                let openWindow = openWindow
                router.openSitesWindow = { openWindow(id: "sites") }
                router.openSiteWindow = { openWindow(value: $0) }
            }
    }
}
