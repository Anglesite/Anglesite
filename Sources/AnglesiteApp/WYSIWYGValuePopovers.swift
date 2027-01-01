import AnglesiteBridgeCore
import SwiftUI

/// The fields of Format ▸ Phrase ▸ Date or Time… (#2831). The page shows the owner's words, and the date
/// is for computers: a calendar or a search engine. Return applies, and Escape cancels.
struct WYSIWYGDatePopoverView: View {
    let context: WYSIWYGValueEdit.Context
    let onCommit: (String?) -> Void
    let onCancel: () -> Void
    @State private var value: WYSIWYGValueEdit.DateValue
    /// A `datetime` of a form that the fields can't show, such as a duration. `nil` when they can.
    @State private var otherForm: String?

    init(context: WYSIWYGValueEdit.Context, onCommit: @escaping (String?) -> Void, onCancel: @escaping () -> Void) {
        self.context = context
        self.onCommit = onCommit
        self.onCancel = onCancel
        let existing = context.value.flatMap { WYSIWYGValueEdit.DateValue(attribute: $0) }
        _value = State(initialValue: existing ?? Self.date(in: context.text))
        _otherForm = State(initialValue: existing == nil && context.value?.isEmpty == false ? context.value : nil)
    }

    /// The date that the words say, as Mail finds one in a message, or today.
    private static func date(in text: String) -> WYSIWYGValueEdit.DateValue {
        if let exact = WYSIWYGValueEdit.DateValue(attribute: text) { return exact }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        let match = detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        guard let date = match?.date else { return .init(date: .now, hasTime: false) }
        // With no time in the words, the detector says noon.
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        return .init(date: date, hasTime: time.hour != 12 || time.minute != 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let text = otherForm {
                TextField("Date for computers", text: Binding(get: { text }, set: { otherForm = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            } else {
                DatePicker("Date", selection: $value.date, displayedComponents: .date)
                Toggle("With a time", isOn: $value.hasTime)
                if value.hasTime {
                    DatePicker("Time", selection: $value.date, displayedComponents: .hourAndMinute)
                }
            }
            WYSIWYGValuePopoverButtons(
                isNew: context.value == nil,
                onCommit: { onCommit(otherForm ?? value.attribute()) },
                onRemove: { onCommit(nil) },
                onCancel: onCancel)
        }
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Date of “\(context.text)”"))
    }
}

/// The fields of Format ▸ Phrase ▸ Ruby Annotation… (#2831): how to say the selected characters, which the
/// page shows small over them. Either all of them have one reading, or each has its own. With nothing in
/// the fields it takes the readings off.
struct WYSIWYGRubyPopoverView: View {
    let context: WYSIWYGValueEdit.Context
    let onCommit: (WYSIWYGValueEdit.Value?) -> Void
    let onCancel: () -> Void
    @State private var fields: WYSIWYGValueEdit.RubyFields
    @FocusState private var focusedField: Int?

    init(
        context: WYSIWYGValueEdit.Context, onCommit: @escaping (WYSIWYGValueEdit.Value?) -> Void, onCancel: @escaping () -> Void
    ) {
        self.context = context
        self.onCommit = onCommit
        self.onCancel = onCancel
        _fields = State(initialValue: .init(context))
    }

    private func commit() {
        onCommit(fields.value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if fields.canSplit {
                Picker("Reading over", selection: Binding(get: { fields.isSplit }, set: { fields.split($0) })) {
                    Text("All of the Text").tag(false)
                    Text("Each Character").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if !fields.isSplit {
                field($fields.whole, of: context.text, at: 0)
            } else if fields.parts.count > 8 {
                ScrollView { parts }.frame(height: 260)
            } else {
                parts
            }
            WYSIWYGValuePopoverButtons(
                isNew: context.value == nil, onCommit: commit, onRemove: { onCommit(nil) }, onCancel: onCancel)
        }
        .frame(width: 260)
        .padding(12)
        .onAppear { focusedField = 0 }
        .onChange(of: fields.isSplit) { focusedField = 0 }
    }

    /// Tab goes from one character to the next.
    private var parts: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(fields.parts.indices, id: \.self) { i in
                GridRow {
                    Text(verbatim: fields.parts[i].text)
                        .accessibilityHidden(true) // the field says it
                    field($fields.parts[i].value, of: fields.parts[i].text, at: i)
                }
            }
        }
    }

    private func field(_ reading: Binding<String>, of text: String, at index: Int) -> some View {
        TextField("Reading", text: reading, prompt: Text("How to say it"))
            .textFieldStyle(.roundedBorder)
            .focused($focusedField, equals: index)
            .onSubmit(commit)
            .accessibilityLabel(Text("Reading of “\(text)”"))
    }
}

private struct WYSIWYGValuePopoverButtons: View {
    let isNew: Bool
    let onCommit: () -> Void
    let onRemove: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack {
            if !isNew { Button("Remove", action: onRemove) }
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button(isNew ? LocalizedStringKey("Add") : LocalizedStringKey("Update"), action: onCommit)
                .keyboardShortcut(.defaultAction)
        }
    }
}
