import AnglesiteCore
import AnglesiteShellCore
import WinUI
import WindowsFoundation

/// Asks before this person's changes go public, on a site that several people edit, and shows how the publish
/// goes. When two people changed the same text, it asks which one to take.
@MainActor
final class PublishDialog {
    private let model: SharedSitePublishModel
    private let dialog = ContentDialog()
    private let all = StackPanel()
    private let message = TextBox()
    private var page: String?
    /// What the dialog shows. The same again stays as it is, because a part of it can have the keyboard.
    private var shown: (phase: SharedSitePublishModel.Phase, items: [SharedSitePublisher.Review.Item])?

    private init(_ model: SharedSitePublishModel) {
        self.model = model
        all.spacing = 12
        message.header = TeamWords.messageTitle
        message.placeholderText = TeamWords.messageExample
        message.description = TeamWords.messageReaders
        message.text = model.message
        message.textChanged.addHandler { [weak self] _, _ in ui { if let self { self.model.message = self.message.text } } }
    }

    /// Shows the dialog until the person is done with it.
    ///
    /// - Returns: The address of the page whose text the person wants to change now.
    static func show(_ model: SharedSitePublishModel, in window: Window) async -> String? {
        let all = PublishDialog(model)
        return await all.show(in: window)
    }

    private func show(in window: Window) async -> String? {
        let scroll = ScrollViewer()
        scroll.content = all
        scroll.maxHeight = max(200, Double(window.content.xamlRoot.size.height) - 260)
        all.margin = Thickness(left: 0, top: 0, right: 16, bottom: 0)
        dialog.xamlRoot = window.content.xamlRoot
        dialog.content = scroll
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            ui { self?.goOn() }
        }
        dialog.secondaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            ui { self?.edit() }
        }
        dialog.closing.addHandler { [weak self] _, args in
            // A publish that runs ends by itself.
            ui { if let self, self.model.isRunning, self.model.sheetPresented { args?.cancel = true } }
        }
        let watch = Watch { [weak self] in self?.update() }
        _ = try? await dialog.showAsync().get()
        watch.stop()
        model.sheetPresented = false
        return page
    }

    private func goOn() {
        if case .questions = model.phase { Task { await model.useChoices() } } else { model.publish() }
    }

    /// Takes the chosen text, and opens its page.
    private func edit() {
        guard case .questions(let questions) = model.phase, let question = questions.first(where: { $0.page != nil }) else { return }
        Task { if await model.useChoices(edits: true) { page = SiteContentChunker.route(forRelativePath: question.path) } }
    }

    private func update() {
        guard model.sheetPresented else {
            try? dialog.hide()
            return
        }
        let now = (phase: model.phase, items: model.review.items)
        if case .questions(let questions) = now.phase { dialog.primaryButtonText = TeamWords.use(questions, model.choices) }
        if let shown, shown == now { return }
        shown = now
        all.children.clear()
        dialog.title = TeamWords.publishTitle
        dialog.primaryButtonText = "Publish"
        dialog.secondaryButtonText = ""
        dialog.closeButtonText = "Not Now"
        dialog.isPrimaryButtonEnabled = true
        dialog.defaultButton = .primary
        switch model.phase {
        case .ready: showChanges()
        case .running(let step):
            dialog.isPrimaryButtonEnabled = false
            TeamDetails.progress(TeamWords.step(step), in: all)
        case .nothingToSend: end(TeamWords.nothingToSend)
        case .needsNewerApp: end(TeamWords.newerApp)
        case .questions(let questions): ask(questions)
        case .failed(let failure):
            dialog.primaryButtonText = "Try Again"
            TeamDetails.show(TeamWords.failure(failure), in: all)
        }
    }

    private func end(_ text: String) {
        all.children.append(wrapped(text))
        dialog.primaryButtonText = ""
        dialog.closeButtonText = "Close"
        dialog.defaultButton = .close
    }

    private func showChanges() {
        let list = StackPanel()
        list.spacing = 8
        for item in model.review.items {
            let text = TeamWords.text(of: item)
            let row = Grid()
            row.columnSpacing = 16
            for (column, words) in [text.title, text.detail].enumerated() {
                let definition = ColumnDefinition()
                definition.width = GridLength(value: 1, gridUnitType: column == 0 ? .star : .auto)
                row.columnDefinitions.append(definition)
                let block = wrapped(words)
                if column == 1 { block.foreground = brush("TextFillColorSecondaryBrush") }
                try? Grid.setColumn(block, Int32(column))
                row.children.append(block)
            }
            list.children.append(row)
        }
        let box = Border()
        box.child = list
        box.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        box.cornerRadius = CornerRadius(topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
        box.background = brush("CardBackgroundFillColorDefaultBrush")
        box.borderBrush = brush("CardStrokeColorDefaultBrush")
        box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        all.children.append(box)
        all.children.append(wrapped(TeamWords.onlyYours))
        all.children.append(message)
    }

    // MARK: The same text

    private func ask(_ questions: [SharedSiteQuestion]) {
        dialog.title = TeamWords.title(of: questions)
        dialog.closeButtonText = "Later"
        dialog.primaryButtonText = TeamWords.use(questions, model.choices)
        if questions.contains(where: { $0.page != nil }) { dialog.secondaryButtonText = "Edit Text" }
        for question in questions {
            let heading = wrapped(TeamWords.place(of: question), style: "BodyStrongTextBlockStyle")
            try? AutomationProperties.setHeadingLevel(heading, .level2)
            all.children.append(heading)
            let texts = question.readableTexts
            add(.ours, of: question, TeamWords.owner(of: question.ours, isOurs: true), TeamWords.content(of: question.ours, text: texts.ours))
            add(.theirs, of: question, TeamWords.owner(of: question.theirs, isOurs: false), TeamWords.content(of: question.theirs, text: texts.theirs))
            if question.canKeepBoth { add(.both, of: question, TeamWords.both, nil) }
        }
        all.children.append(wrapped(TeamWords.otherText, style: "CaptionTextBlockStyle"))
    }

    private func add(_ choice: SharedTextMerge.Choice, of question: SharedSiteQuestion, _ title: String, _ text: String?) {
        let parts = StackPanel()
        parts.spacing = 2
        parts.children.append(wrapped(title))
        if let text {
            let words = wrapped(text)
            words.foreground = brush("TextFillColorSecondaryBrush")
            words.maxLines = 8
            words.textTrimming = .characterEllipsis
            parts.children.append(words)
        }
        let button = RadioButton()
        button.groupName = question.id
        button.content = parts
        button.isChecked = (model.choices[question.id] ?? question.suggestion) == choice
        try? AutomationProperties.setName(button, [title, text].compactMap { $0 }.joined(separator: ". "))
        try? AutomationProperties.setAutomationId(button, "choice-\(choice)")
        button.onClick { [weak self] in
            guard let self, model.choices[question.id] != choice else { return }
            model.choices[question.id] = choice
        }
        all.children.append(button)
    }
}
