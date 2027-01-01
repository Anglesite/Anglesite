import AnglesiteCore
import AppKit
import SwiftUI

/// The texts that this person and a teammate both changed. For each one the person chooses which text
/// goes on the site. It comes only at Publish.
struct SharedSiteQuestionsView: View {
    let questions: [SharedSiteQuestion]
    @Binding var choices: [SharedSiteQuestion.ID: SharedTextMerge.Choice]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(questions) { question in
                        VStack(alignment: .leading, spacing: 8) {
                            Self.place(of: question).font(.headline)
                            let texts = question.readableTexts
                            card(question, .ours, Self.owner(question.ours, isOurs: true), texts.ours, question.ours)
                            card(question, .theirs, Self.owner(question.theirs, isOurs: false), texts.theirs, question.theirs)
                            if question.canKeepBoth { both(question) }
                        }
                    }
                }
            }
            .frame(maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)
            Text("The other text stays in the site's history on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: The words

    static func title(_ questions: [SharedSiteQuestion]) -> Text {
        let names = Set(questions.map(\.theirs.author))
        if names.count == 1, let name = names.first ?? nil { return Text("You and \(name) changed the same text") }
        return Text("You and your team changed the same text")
    }

    static func useTitle(
        _ questions: [SharedSiteQuestion], _ choices: [SharedSiteQuestion.ID: SharedTextMerge.Choice]
    ) -> LocalizedStringKey {
        guard questions.count == 1, let question = questions.first else { return "Use These Texts" }
        switch choices[question.id] ?? question.suggestion {
        case .ours: return "Use Yours"
        case .theirs: return question.theirs.author.map { "Use \($0)'s" } ?? "Use Your Teammate's"
        case .both: return "Use Both"
        }
    }

    private static func place(of question: SharedSiteQuestion) -> Text {
        let name = question.page ?? question.path
        guard let detail = question.place.last else { return Text("On \(name)") }
        let words = detail.replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        return Text("On \(name), \(words)")
    }

    private static func owner(_ version: SharedSiteQuestion.Version, isOurs: Bool) -> Text {
        let time = version.date.map { $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened) }
        let name = version.author ?? String(localized: "Your teammate")
        return switch (isOurs, time) {
        case (true, let time?): Text("Yours, \(time)")
        case (true, nil): Text("Yours")
        case (false, let time?): Text("\(name), \(time), published")
        case (false, nil): Text("\(name), published")
        }
    }

    // MARK: The choices

    private func isChosen(_ question: SharedSiteQuestion, _ choice: SharedTextMerge.Choice) -> Bool {
        (choices[question.id] ?? question.suggestion) == choice
    }

    private func card(
        _ question: SharedSiteQuestion, _ choice: SharedTextMerge.Choice, _ owner: Text, _ text: String?, _ version: SharedSiteQuestion.Version
    ) -> some View {
        let chosen = isChosen(question, choice)
        return Button { choices[question.id] = choice } label: {
            HStack(alignment: .top, spacing: 10) {
                mark(chosen)
                VStack(alignment: .leading, spacing: 4) {
                    owner.font(.callout.weight(.medium))
                    if version.isDeleted {
                        Text("Deleted").foregroundStyle(.secondary)
                    } else if let text {
                        Text(verbatim: text).lineLimit(8).frame(maxWidth: .infinity, alignment: .leading)
                    } else if let image = version.contents.flatMap(NSImage.init(data:)) {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 200, maxHeight: 120, alignment: .leading)
                            .accessibilityLabel(Text("Picture"))
                    } else {
                        Text(Int64(version.contents?.count ?? 0), format: .byteCount(style: .file)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(chosen ? 0.6 : 0.25), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(chosen ? Color.accentColor : .clear, lineWidth: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func both(_ question: SharedSiteQuestion) -> some View {
        let chosen = isChosen(question, .both)
        return Button { choices[question.id] = .both } label: {
            HStack(spacing: 10) {
                mark(chosen)
                Text("Both, one after the other")
            }
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func mark(_ isChosen: Bool) -> some View {
        Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
            .foregroundStyle(isChosen ? Color.accentColor : .secondary)
            .accessibilityHidden(true)
    }
}
