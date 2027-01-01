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

/// The field of Format ▸ Phrase ▸ Ruby Annotation… (#2831): how to say the selected characters, which the
/// page shows small over them. An empty field takes it off.
struct WYSIWYGRubyPopoverView: View {
    let context: WYSIWYGValueEdit.Context
    let onCommit: (String?) -> Void
    let onCancel: () -> Void
    @State private var reading: String
    @FocusState private var isFieldFocused: Bool

    init(context: WYSIWYGValueEdit.Context, onCommit: @escaping (String?) -> Void, onCancel: @escaping () -> Void) {
        self.context = context
        self.onCommit = onCommit
        self.onCancel = onCancel
        _reading = State(initialValue: context.value ?? "")
    }

    private func commit() {
        let reading = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        onCommit(reading.isEmpty ? nil : reading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Reading", text: $reading, prompt: Text("How to say it"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .focused($isFieldFocused)
                .onSubmit(commit)
                .accessibilityLabel(Text("Reading of “\(context.text)”"))
            WYSIWYGValuePopoverButtons(
                isNew: context.value == nil, onCommit: commit, onRemove: { onCommit(nil) }, onCancel: onCancel)
        }
        .padding(12)
        .onAppear { isFieldFocused = true }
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
