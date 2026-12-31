import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// #2330: the app words every suggestion card, so Core needs no English. Each kind gets a label and
/// detail; an editable kind gets a field label; summary-only kinds never show the tool's raw text
/// as something to edit.
@Suite("AssistantProposalCopy")
struct AssistantProposalCopyTests {
    private static let kinds: [AssistantProposal.Kind] = [
        .pageEdit(.text), .pageEdit(.setting), .pageEdit(.image), .pageEdit(.instruction), .pageEdit(.style),
        .blockRewrite(original: "Old text"),
        .imageDescription,
        .theme(name: "Warm"),
        .siteColors,
        .socialCalendar(weeks: 4, pillars: ["Recipes", "Events"]),
        .syndication(postTitle: "Hello"),
        .integration(name: "Comments"),
        .brandVoice(BrandVoiceAnswers(audience: "Neighbors", toneWords: ["warm"], brandTerms: [], avoidPhrases: [])),
    ]

    @Test("every kind has a label and a detail", arguments: kinds)
    func everyKindIsWorded(_ kind: AssistantProposal.Kind) {
        let card = AssistantProposalCopy.card(for: AssistantProposal(kind: kind, text: "x"))
        #expect(!card.label.isEmpty)
        #expect(card.detail?.isEmpty == false)
        if kind.isEditable { #expect(!card.fieldLabel.isEmpty) }
    }

    @Test("a page edit that may not work says so, after its usual detail (#2407)")
    func mayNotApplyWarns() {
        let plain = AssistantProposalCopy.card(for: AssistantProposal(kind: .pageEdit(.text), text: "x"))
        let warned = AssistantProposalCopy.card(
            for: AssistantProposal(kind: .pageEdit(.text), text: "x", mayNotApply: true))
        #expect(plain.detail?.contains(AssistantProposalCopy.mayNotApplyMessage) == false)
        #expect(warned.detail?.hasPrefix(plain.detail ?? "-") == true)
        #expect(warned.detail?.hasSuffix(AssistantProposalCopy.mayNotApplyMessage) == true)
    }

    @Test("a decorative image explains what an empty description does")
    func decorativeImageExplains() {
        let card = AssistantProposalCopy.card(for: AssistantProposal(kind: .imageDescription, text: ""))
        #expect(!card.emptyExplanation.isEmpty)
    }

    @Test("the block rewrite and theme name what they change")
    func namesTheChange() {
        #expect(AssistantProposalCopy.card(for: AssistantProposal(kind: .blockRewrite(original: "Old text"), text: "New"))
            .detail?.contains("Old text") == true)
        #expect(AssistantProposalCopy.card(for: AssistantProposal(kind: .theme(name: "Warm"), text: "Soft."))
            .detail?.contains("Warm") == true)
    }

    @Test("brand voice shows the owner's answers")
    func brandVoiceShowsAnswers() {
        let answers = BrandVoiceAnswers(audience: "Neighbors", toneWords: ["warm", "plain"], brandTerms: ["Café Ruby"], avoidPhrases: [])
        let card = AssistantProposalCopy.card(for: AssistantProposal(kind: .brandVoice(answers), text: ""))
        #expect(card.text.contains("Neighbors"))
        #expect(card.text.contains("Café Ruby"))
    }
}
