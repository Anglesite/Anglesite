import SwiftUI

extension View {
    /// Gives a small symbol or text button in the content a comfortable size for a finger, and a pointer
    /// effect for a trackpad or mouse (#1435, platform spec §2–3). Bars, lists, and prominent buttons
    /// get theirs from the system. Put it on the button's label.
    nonisolated func inputTarget() -> some View {
        frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
            .contentShape(.hoverEffect, .rect(cornerRadius: 10))
            .hoverEffect(.highlight)
    }

    /// Lets content that explains something scroll when the window is too short for it: a small
    /// Stage Manager window, or a large text size. It stays centered while it fits.
    func scrollsWhenShort() -> some View {
        ViewThatFits(in: .vertical) {
            self
            ScrollView { self }
        }
    }
}
