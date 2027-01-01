#if os(macOS)
import AnglesiteBridgeCore
import AnglesiteCore
import AppKit

extension NSPasteboard: WYSIWYGPasteboard {
    private static let blockType = PasteboardType(WYSIWYGBlockClipboardPayload.pasteboardType)

    /// HTML, plain text and the block, as one pasteboard item.
    public func write(html: String, plainText: String, block: Data?) {
        clearContents()
        setString(plainText, forType: .string)
        setData(Data(html.utf8), forType: .html)
        if let block { add(block: block) }
    }

    public func add(block: Data) {
        setData(block, forType: Self.blockType)
    }

    public func block() -> Data? {
        data(forType: Self.blockType)
    }
}
#endif
