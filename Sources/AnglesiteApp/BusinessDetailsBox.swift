import AnglesiteCore
import SwiftUI

/// The business details box in Website Settings ▸ Website: how visitors reach the owner.
///
/// It is the one place for the business's public phone number and email address. The publish check
/// lets both pass on every page.
struct BusinessDetailsBox: View {
    @Bindable var model: PlistEditorModel

    private enum Field: Hashable {
        case name, telephone, email, streetAddress, locality, region, postalCode, hours
    }

    @FocusState private var focusedField: Field?

    var body: some View {
        SettingsBox(title: "Business Details") {
            VStack(alignment: .leading, spacing: 8) {
                note("Everyone can see these on your site. Fill in only what you want visitors to have.")
                fields
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.businessDetailsLoadFailed)
                if let error = model.businessDetailsError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.status(.warning))
                        .font(.callout)
                    if let detail = model.businessDetailsErrorDetail { FailureDetailsView(detail: detail) }
                }
            }
        }
        // Saved when the owner leaves the box, not at each field: every save is a step in the
        // site's history.
        .onChange(of: focusedField) { oldField, newField in
            if oldField != nil, newField == nil {
                Task { await model.saveBusinessDetails() }
            }
        }
    }

    private var fields: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            row("Name", text: $model.businessDetails.name, field: .name)
            GridRow {
                label("Phone number")
                VStack(alignment: .leading, spacing: 2) {
                    textField("Phone number", text: $model.businessDetails.telephone, field: .telephone)
                    note("Your site shows this number at the bottom of every page.")
                }
            }
            row("Email address", text: $model.businessDetails.email, field: .email)
            row("Street", text: $model.businessDetails.streetAddress, field: .streetAddress)
            row("City", text: $model.businessDetails.locality, field: .locality)
            row("State or region", text: $model.businessDetails.region, field: .region)
            row("ZIP or postal code", text: $model.businessDetails.postalCode, field: .postalCode)
            GridRow {
                label("Hours")
                VStack(alignment: .leading, spacing: 2) {
                    TextEditor(text: $model.businessHoursText)
                        .font(.body)
                        .frame(minWidth: 260, minHeight: 72)
                        .overlay { RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.25)) }
                        .focused($focusedField, equals: .hours)
                        .accessibilityLabel("Hours")
                    note("One line for each group of days, such as “Tuesday to Friday, 9 AM to 5 PM”.")
                }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, text: Binding<String>, field: Field) -> some View {
        GridRow {
            label(title)
            textField(title, text: text, field: field)
        }
    }

    private func label(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .frame(minWidth: 160, alignment: .leading)
    }

    private func textField(_ title: LocalizedStringKey, text: Binding<String>, field: Field) -> some View {
        TextField(title, text: text, prompt: Text(verbatim: ""))
            .labelsHidden()
            .frame(minWidth: 220)
            .focused($focusedField, equals: field)
            .onSubmit { Task { await model.saveBusinessDetails() } }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
