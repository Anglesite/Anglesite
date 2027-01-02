import AnglesiteCore
import AnglesiteShellCore
import Foundation
import WinUI
import WindowsFoundation

/// What the safety check found, so that nothing was published: each item in plain words, with its page and
/// the repair that Anglesite can make.
@MainActor
final class FindingsDialog {
    private let source: URL
    private let dialog = ContentDialog()
    private var page: String?

    private init(source: URL) { self.source = source }

    /// - Parameters:
    ///   - failures: What the check found.
    ///   - source: The site's `Source/`.
    ///   - window: Where to show it.
    /// - Returns: The address of the page that the person wants to see.
    static func show(_ failures: [PreDeployCheck.ScanFailure], source: URL, in window: Window) async -> String? {
        let all = FindingsDialog(source: source)
        return await all.show(failures.map(TeamWords.finding), in: window)
    }

    private func show(_ findings: [TeamWords.Finding], in window: Window) async -> String? {
        let all = StackPanel()
        all.spacing = 12
        all.margin = Thickness(left: 0, top: 0, right: 16, bottom: 0)
        all.children.append(wrapped(TeamWords.blocked))
        all.children.append(wrapped(TeamWords.blockedNext, style: "BodyStrongTextBlockStyle"))
        for finding in findings { all.children.append(card(finding)) }
        let scroll = ScrollViewer()
        scroll.content = all
        scroll.maxHeight = max(200, Double(window.content.xamlRoot.size.height) - 260)
        dialog.xamlRoot = window.content.xamlRoot
        dialog.title = TeamWords.blockedTitle
        dialog.content = scroll
        dialog.closeButtonText = "Later"
        dialog.defaultButton = .close
        let titles = findings.map(\.title).joined(separator: ", ")
        await LogCenter.shared.append(source: "window", level: .info, text: "the safety check stopped the publish: \(titles)")
        _ = try? await dialog.showAsync().get()
        return page
    }

    private func card(_ finding: TeamWords.Finding) -> Border {
        let all = StackPanel()
        all.spacing = 8
        let title = wrapped(finding.title, style: "BodyStrongTextBlockStyle")
        try? AutomationProperties.setHeadingLevel(title, .level2)
        all.children.append(title)
        if let page = finding.page { all.children.append(wrapped("On \(page)", style: "CaptionTextBlockStyle")) }
        all.children.append(wrapped(finding.consequence))
        if let detail = finding.detail { all.children.append(TeamDetails.expander(detail)) }
        if let page = finding.page {
            all.children.append(button("Show the Page") { [weak self] in
                self?.page = page
                try? self?.dialog.hide()
            })
        }
        switch finding.repair {
        case .allowPhone(let excerpt)?: addNumbers(excerpt, to: all)
        case .ignoreFile(let path)?: addRemoval(of: path, to: all)
        // The Mac app has more repairs. Here, the text says what to do.
        case .linkEmail?, .typesetSource?, .snapshotBackup?, nil: break
        }
        let box = Border()
        box.child = all
        box.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        box.cornerRadius = CornerRadius(topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
        box.background = brush("CardBackgroundFillColorDefaultBrush")
        box.borderBrush = brush("CardStrokeColorDefaultBrush")
        box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        return box
    }

    private func button(_ title: String, _ action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.onClick(action)
        return button
    }

    // MARK: Repairs

    /// The check doesn't tell the number, so the button first finds it in the site's files. The person sees
    /// which number everyone will be able to read before they allow it.
    private func addNumbers(_ excerpt: String?, to panel: StackPanel) {
        let place = StackPanel()
        place.spacing = 8
        let numbers = PublicPhoneNumbers(sourceDirectory: source)
        place.children.append(button(TeamWords.Repair.allowNumber) { [weak self] in
            Task {
                let found = await Task.detached { numbers.candidates(excerpt: excerpt) }.value
                guard let self else { return }
                place.children.clear()
                guard !found.isEmpty else { return self.say(TeamWords.Repair.numberNotFound, in: place) }
                self.say(TeamWords.Repair.allowExplanation, in: place)
                for number in found {
                    place.children.append(self.button("Allow \(number.written), in \(number.file)") {
                        Task {
                            let isAllowed: Bool
                            do { isAllowed = try await numbers.allow(number.digits) } catch { isAllowed = false }
                            // Not the number, because the log can leave the PC.
                            await LogCenter.shared.append(
                                source: "safety-check", level: isAllowed ? .info : .error,
                                text: "Allow This Number: a number in \(number.file) \(isAllowed ? "is now public" : "wasn't added")")
                            place.children.clear()
                            self.say(isAllowed ? TeamWords.Repair.allowed : TeamWords.Repair.numberNotAllowed, in: place)
                        }
                    })
                }
            }
        })
        panel.children.append(place)
    }

    private func addRemoval(of path: String, to panel: StackPanel) {
        let place = StackPanel()
        place.children.append(button(TeamWords.Repair.removeFile) { [weak self, source] in
            Task {
                let outcome = await IgnoreFileRepair().repair(sourceDirectory: source, relPath: path)
                let isRemoved = switch outcome {
                case .repaired, .alreadyRepaired: true
                case .refused, .failed: false
                }
                await LogCenter.shared.append(source: "safety-check", level: isRemoved ? .info : .error, text: "Remove It: \(path): \(outcome)")
                place.children.clear()
                self?.say(isRemoved ? TeamWords.Repair.removed : TeamWords.Repair.notRemoved, in: place)
            }
        })
        panel.children.append(place)
    }

    private func say(_ text: String, in panel: StackPanel) {
        let words = wrapped(text)
        panel.children.append(words)
        announce(text, from: words)
    }
}
