import AnglesiteCore
import AnglesiteShellCore
import WinUI

/// What a window shows in the place of the preview: a large line, a text, the progress, and buttons.
@MainActor
final class StatusView {
    /// The content. A change shows at once.
    struct Content {
        struct Button {
            let title: String
            let action: @MainActor () -> Void
        }
        enum Progress: Equatable {
            /// How much is done isn't known.
            case running
            case percent(Int)
        }

        var heading: String
        var text: String
        var progress: Progress?
        /// The first one is what most people want.
        var buttons: [Button] = []
        /// Sites that were open last, with a title above them.
        var recent: [Button] = []
    }

    let view = ScrollViewer()

    private let heading = TextBlock()
    private let text = TextBlock()
    private let bar = ProgressBar()
    private let buttons = StackPanel()
    private let recentTitle = TextBlock()
    private let recent = StackPanel()
    private var shown: (heading: String, text: String)?

    init() {
        heading.style = style("TitleTextBlockStyle")
        try? AutomationProperties.setHeadingLevel(heading, .level1)
        text.style = style("BodyTextBlockStyle")
        recentTitle.style = style("BodyStrongTextBlockStyle")
        recentTitle.text = "Recent sites"
        try? AutomationProperties.setHeadingLevel(recentTitle, .level2)
        for block in [heading, text, recentTitle] { block.textWrapping = .wrap }
        buttons.orientation = .horizontal
        buttons.spacing = 8
        recent.spacing = 4
        try? AutomationProperties.setName(bar, "Progress")

        let all = StackPanel()
        all.spacing = 16
        all.maxWidth = 560
        all.horizontalAlignment = .center
        all.verticalAlignment = .center
        all.margin = Thickness(left: 32, top: 32, right: 32, bottom: 32)
        for part in [heading, text, bar, buttons, recentTitle, recent] as [FrameworkElement] { all.children.append(part) }
        view.content = all
        view.verticalScrollBarVisibility = .auto
    }

    func show(_ content: Content) {
        heading.text = content.heading
        text.text = content.text
        bar.visibility = content.progress == nil ? .collapsed : .visible
        switch content.progress {
        case .percent(let percent):
            bar.isIndeterminate = false
            bar.value = Double(percent)
        case .running: bar.isIndeterminate = true
        case nil: bar.isIndeterminate = false
        }
        // New texts only: a download changes the bar a hundred times, and the buttons can have the focus.
        guard shown?.heading != content.heading || shown?.text != content.text || !content.recent.isEmpty else { return }
        shown = (content.heading, content.text)
        fill(buttons, with: content.buttons, firstIsMain: true)
        buttons.visibility = content.buttons.isEmpty ? .collapsed : .visible
        fill(recent, with: content.recent, firstIsMain: false)
        recentTitle.visibility = content.recent.isEmpty ? .collapsed : .visible
        announce("\(content.heading). \(content.text)", from: heading)
    }

    private func fill(_ panel: StackPanel, with contents: [Content.Button], firstIsMain: Bool) {
        panel.children.clear()
        for (index, content) in contents.enumerated() {
            let button = Button()
            button.content = content.title
            if firstIsMain, index == 0, let accent = style("AccentButtonStyle") { button.style = accent }
            button.onClick(content.action)
            panel.children.append(button)
        }
    }
}
