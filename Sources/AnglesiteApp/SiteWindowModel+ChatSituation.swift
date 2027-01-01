import Foundation
import AnglesiteBridgeCore
import AnglesiteCore

/// What the owner looks at when they send a chat message.
struct ChatSituation: Equatable {
    /// The address of the page in the preview, such as `/about`. `nil` when another pane is open.
    var pageRoute: String?
    var element: SelectedElement?
}

extension SiteWindowModel {
    /// The page and the selected element, read from the editor that is on screen now. This is the one
    /// place that answers "what is selected" for the assistant. It keeps no copy, so a page change, a
    /// delete or a reload that removes the element can't leave an old one behind.
    ///
    /// Text selected in a code or post editor is not an element, and neither is a Navigator row.
    var chatSituation: ChatSituation {
        switch mainPaneMode {
        case .preview:
            return ChatSituation(pageRoute: preview.shownPage?.route ?? preview.activeRoute ?? "/", element: selectedCanvasElement)
        case .editor(let file):
            guard let componentEditor, componentEditor.file.id == file.id else { return ChatSituation() }
            return ChatSituation(element: componentEditor.selectedNode?.selectedElement(in: componentEditor.relativePath))
        default:
            return ChatSituation()
        }
    }

    private var selectedCanvasElement: SelectedElement? {
        // After a move to another page, the old page's canvas stays until the new one has its model,
        // and for good when the new page can't be edited. Its selection is not on screen any more.
        guard let canvas = preview.wysiwygCanvas, let id = canvas.selectedBlockId,
              preview.shownPage?.sourcePath == preview.editModePath
        else { return nil }
        return canvas.model.selectedElement(id)
    }
}
