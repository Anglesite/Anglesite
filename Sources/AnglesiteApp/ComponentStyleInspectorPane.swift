import SwiftUI
import WebKit
import AnglesiteCore

/// Style tab of the unified inspector while a component is open (#714 slice 3): the values of one
/// rule in the sections of CSS, then all rules of the component and the computed values of the selected
/// element. The add-rule and collapse state is owned here.
///
/// `webView` is the harness canvas's live handle. This pane shows a value in it while a control changes,
/// and asks it what CSS its browser has; the model has no webview handle of its own.
struct ComponentStyleInspectorPane: View {
    @Bindable var model: ComponentEditorModel
    var webView: WKWebView?
    @State private var newRuleSelector: String = ""
    @State private var newRuleMedia: String = ""
    @State private var collapsedConditions: Set<String> = []
    @State private var support = StyleSupport()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.conflict {
                    ComponentConflictBanner(model: model)
                }
                if let writeError = model.writeError {
                    ComponentWriteErrorBanner(model: model, failure: writeError)
                }
                valuesGroup
                rulesGroup
                computedGroup
            }
            .padding(10)
        }
        .task(id: webView.map(ObjectIdentifier.init)) { await askSupport() }
    }

    // MARK: - The values of one rule

    @ViewBuilder private var valuesGroup: some View {
        if let sections = model.styleSections, let catalog = model.cssProperties, let target = model.styleTarget {
            targetPicker(target)
            if model.pickedRuleIndex == nil { conditionPicker }
            StyleSectionsView(
                sections: sections, catalog: catalog, support: support,
                variables: model.styleCascade?.customProperties ?? [], actions: actions)
                .id(target.id)
        } else {
            Text("Select an element in the canvas to change its style.").foregroundStyle(.secondary)
        }
    }

    /// Says which rule the sections show, and so what else a change reaches.
    private func targetPicker(_ target: StyleTarget) -> some View {
        LabeledContent("Change") {
            Menu {
                ForEach(model.styleTargets) { other in
                    Button {
                        model.pickedRuleIndex = nil
                        model.styleTargetID = other.id
                    } label: {
                        other.ruleIndex == nil ? Text("\(other.id) (new rule)") : Text(verbatim: other.id)
                    }
                }
            } label: {
                Text(verbatim: target.selector).font(.system(.body, design: .monospaced))
            }
            .disabled(model.styleTargets.isEmpty)
        }
    }

    /// Says when a change applies. The conditions that the component has come first.
    private var conditionPicker: some View {
        LabeledContent("When") {
            Menu {
                let conditions = model.model.map { StyleCondition.conditions(in: $0) } ?? (used: [], other: [])
                Button("Always") { model.styleCondition = .always }
                if !conditions.used.isEmpty {
                    Section("In this component") { conditionButtons(conditions.used) }
                }
                Section("New") { conditionButtons(conditions.other) }
            } label: {
                Text(verbatim: StyleNames.title(of: model.styleCondition))
            }
        }
    }

    private func conditionButtons(_ conditions: [StyleCondition]) -> some View {
        ForEach(conditions) { condition in
            Button { model.styleCondition = condition } label: { Text(verbatim: StyleNames.title(of: condition)) }
        }
    }

    private var actions: StyleActions {
        StyleActions(
            set: { property, value in
                guard await isAccepted(property.name, value) else { return false }
                return await model.setStyle(property.name, to: value)
            },
            remove: { property in await model.removeStyle(property.name) },
            preview: { property, value in
                // The preview can't be in a condition, so it would show a change that the page does not have now.
                guard let target = model.styleTarget, target.atRules.allSatisfy({ $0.name == "layer" }) else { return }
                let script = value.map {
                    "window.anglesiteCanvas?.scrub?.(\(jsStringLiteral(target.browserSelector)), \(jsStringLiteral(property.name)), \(jsStringLiteral($0)))"
                }
                Task { _ = try? await webView?.evaluateJavaScript(script ?? "window.anglesiteCanvas?.clearScrub?.()") }
            })
    }

    /// Whether the preview's browser takes the value. With no browser to ask, the edit server still
    /// refuses a value that would change more than its own declaration.
    private func isAccepted(_ property: String, _ value: String) async -> Bool {
        let script = "CSS.supports(\(jsStringLiteral(property)), \(jsStringLiteral(value)))"
        return (try? await webView?.evaluateJavaScript(script)) as? Bool ?? true
    }

    private func askSupport() async {
        guard let webView, let catalog = model.cssProperties,
              let support = StyleSupport(reply: try? await webView.evaluateJavaScript(StyleSupport.script(for: catalog))) else { return }
        self.support = support
    }

    // MARK: - All rules

    private var rulesGroup: some View {
        GroupBox("All Rules") {
            if let styles = model.model?.styles, !styles.isEmpty {
                let groups = ComponentStyleGrouping.groups(from: styles)
                ForEach(Array(groups.enumerated()), id: \.offset) { groupIndex, group in
                    DisclosureGroup(isExpanded: isExpanded(group.conditions)) {
                        ForEach(Array(group.rules.enumerated()), id: \.element.index) { position, indexed in
                            ruleRow(ruleIndex: indexed.index, rule: indexed.rule)
                            if position < group.rules.count - 1 {
                                Divider()
                            }
                        }
                    } label: {
                        Group {
                            if let conditions = group.conditions { Text(verbatim: conditions) } else { Text("Base styles") }
                        }
                        .font(.caption).bold()
                    }
                    if groupIndex < groups.count - 1 {
                        Divider()
                    }
                }
            } else {
                Text("No scoped styles").foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    TextField("New selector, e.g. .card-footer", text: $newRuleSelector)
                        .font(.system(.caption, design: .monospaced))
                    TextField("Condition, e.g. (min-width: 768px)", text: $newRuleMedia)
                        .font(.system(.caption, design: .monospaced))
                }
                Button("Add Rule") {
                    let selector = newRuleSelector.trimmingCharacters(in: .whitespaces)
                    guard !selector.isEmpty else { return }
                    let media = ComponentStyleGrouping.normalizeMediaCondition(newRuleMedia)
                    Task {
                        await model.addStyleRule(selector: selector, media: media.isEmpty ? nil : media, declarations: [])
                        newRuleSelector = ""
                        newRuleMedia = ""
                    }
                }
                .disabled(newRuleSelector.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    /// Whether the rules in these conditions show. They do until someone closes them.
    private func isExpanded(_ conditions: String?) -> Binding<Bool> {
        let key = conditions ?? ""
        return Binding(
            get: { !collapsedConditions.contains(key) },
            set: { expanded in
                if expanded {
                    collapsedConditions.remove(key)
                } else {
                    collapsedConditions.insert(key)
                }
            }
        )
    }

    /// One rule's selector and declarations, as text.
    @ViewBuilder
    private func ruleRow(ruleIndex: Int, rule: ComponentModel.StyleRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("selector", text: selectorBinding(for: rule))
                .font(.system(.caption, design: .monospaced))
                .textFieldStyle(.plain)
                .bold()
                .onSubmit { model.commitSelector(rule: rule) }
            ForEach(Array(rule.declarations.enumerated()), id: \.offset) { _, decl in
                HStack(spacing: 4) {
                    TextField("property", text: propertyBinding(for: decl))
                        .font(.system(.caption, design: .monospaced))
                        .textFieldStyle(.plain)
                        .frame(width: 110)
                        .onSubmit { Task { await model.commitDeclaration(ruleIndex: ruleIndex, rule: rule, decl: decl) } }
                    Text(":")
                    declarationValueField(ruleIndex: ruleIndex, rule: rule, decl: decl)
                    Button(role: .destructive) {
                        model.removeDeclaration(rule: rule, decl: decl)
                    } label: {
                        Label("Remove declaration", systemImage: "minus.circle")
                            .labelStyle(.iconOnly)
                            .minimumHitRegion()
                    }
                    .buttonStyle(.plain)
                    .help("Remove declaration")
                    .accessibilityLabel("Remove \(decl.property)")
                }
            }
            // Adding a property is the work of the sections: they know its name and its values.
            Button("Show in Sections") { model.pickedRuleIndex = ruleIndex }
                .font(.caption2)
                .buttonStyle(.plain)
                .disabled(model.pickedRuleIndex == ruleIndex)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private func selectorBinding(for rule: ComponentModel.StyleRule) -> Binding<String> {
        Binding(
            get: { model.selectorDraft(for: rule) },
            set: { model.setSelectorDraft($0, for: rule) }
        )
    }

    private func propertyBinding(for decl: ComponentModel.Declaration) -> Binding<String> {
        Binding(
            get: { model.propertyDraft(for: decl) },
            set: { model.setPropertyDraft($0, for: decl) }
        )
    }

    @ViewBuilder
    private func declarationValueField(
        ruleIndex: Int,
        rule: ComponentModel.StyleRule,
        decl: ComponentModel.Declaration
    ) -> some View {
        let valueBinding = Binding(
            get: { model.valueDraft(for: decl) },
            set: { model.setValueDraft($0, for: decl) }
        )
        HStack(spacing: 4) {
            TextField("value", text: valueBinding)
                .font(.system(.caption, design: .monospaced))
                .textFieldStyle(.plain)
                .onSubmit { Task { await model.commitDeclaration(ruleIndex: ruleIndex, rule: rule, decl: decl) } }
            if CSSColor.colorProperties.contains(decl.property),
               let color = CSSColor.parse(valueBinding.wrappedValue) {
                ColorPicker("", selection: Binding(
                    get: { color },
                    set: { newColor in
                        let formatted = CSSColor.format(newColor)
                        model.setValueDraft(formatted, for: decl)
                        webView?.evaluateJavaScript(
                            "window.anglesiteCanvas?.scrub?.(\(jsStringLiteral(rule.selector)), \(jsStringLiteral(decl.property)), \(jsStringLiteral(formatted)))"
                        )
                        model.debounceColorCommit(ruleIndex: ruleIndex, rule: rule, decl: decl) {
                            Task { _ = try? await webView?.evaluateJavaScript("window.anglesiteCanvas?.clearScrub?.()") }
                        }
                    }
                ))
                .labelsHidden()
            }
        }
    }

    /// Escapes a Swift string into a double-quoted JS string literal for
    /// interpolation into `evaluateJavaScript` call sites.
    private func jsStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    // MARK: - Computed

    private var computedGroup: some View {
        GroupBox("Computed") {
            if model.computedStyles.isEmpty {
                Text("Select an element in the canvas").foregroundStyle(.secondary)
            } else {
                ForEach(model.computedStyles.sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                    LabeledContent(key, value: value)
                        .font(.system(.caption, design: .monospaced))
                }
            }
        }
    }
}
