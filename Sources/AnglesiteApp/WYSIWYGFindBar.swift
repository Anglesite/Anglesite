import AnglesiteBridgeCore
import SwiftUI

/// The WYSIWYG canvas's native find bar (#1588 Task 19, design doc §4: "native ⌘F find bar").
/// Thin chrome over `WYSIWYGCanvasController.find(backwards:)` — WebKit owns match
/// highlighting/scrolling via `WKWebView.find` itself. `EditMenuSkeletonCommands.performFind()`
/// flips `controller.isFindBarPresented` on; the "Done" button (or Escape) flips it back off.
struct WYSIWYGFindBar: View {
    @Bindable var controller: WYSIWYGCanvasController
    @FocusState private var focused: Bool

    var body: some View {
        if controller.isFindBarPresented {
            HStack {
                TextField("Find", text: $controller.findQuery)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { controller.find() }
                    .frame(maxWidth: 240)
                if controller.findFoundNothing {
                    Text("Not found").foregroundStyle(.secondary)
                }
                Button {
                    controller.find(backwards: true)
                } label: {
                    Label("Find Previous", systemImage: "chevron.up")
                        .labelStyle(.iconOnly)
                }
                .help("Find Previous")
                Button {
                    controller.find()
                } label: {
                    Label("Find Next", systemImage: "chevron.down")
                        .labelStyle(.iconOnly)
                }
                .help("Find Next")
                Button("Done") {
                    controller.isFindBarPresented = false
                    controller.focusCanvas()
                }
                .keyboardShortcut(.escape)
            }
            .padding(8)
            .background(.bar)
            .onAppear { focused = true }
        }
    }
}
