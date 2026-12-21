import AnglesiteCore
import SwiftUI

/// The QR Codes sheet (#2556): saved codes on the left, the code being edited on the right, with
/// a live preview in the site's brand and a scan check before export.
struct QRCodeSheetView: View {
    @Bindable var model: QRCodeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            savedCodes
                .frame(width: 190)
            Divider()
            editor
        }
        .padding()
        .frame(minWidth: 760, minHeight: 540)
        .onChange(of: model.draft) { model.refresh() }
    }

    private var savedCodes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Saved QR Codes").font(.headline)
            if model.entries.isEmpty {
                Text("No saved QR codes yet.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            List(model.entries) { entry in
                Button {
                    model.select(entry)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                        Text(entry.route).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .listRowBackground(entry.id == model.draft.id ? Color.accentColor.opacity(0.15) : Color.clear)
                .contextMenu {
                    Button("Delete", role: .destructive) { model.delete(entry) }
                }
            }
            Button {
                model.newCode()
            } label: {
                Label("New QR Code", systemImage: "plus")
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("QR Code").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            HStack(alignment: .top, spacing: 16) {
                fields
                preview
            }

            status

            HStack {
                Button(model.draftIsSaved ? String(localized: "Save Changes") : String(localized: "Save")) { model.saveDraft() }
                Spacer()
                Button("Copy") { model.copyToPasteboard() }
                    .disabled(!model.canExport)
                Menu("Export") {
                    ForEach(QRCodeModel.ExportFormat.allCases) { format in
                        Button(format.label) { model.export(format) }
                    }
                }
                .fixedSize()
                .disabled(!model.canExport)
            }
        }
    }

    private var fields: some View {
        Form {
            TextField("Name", text: $model.draft.name)
            TextField("Page", text: $model.draft.route)
            if let url = model.targetURL {
                Text(url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
            }
            Toggle("Show logo", isOn: $model.draft.showsLogo)
                .disabled(!model.hasLogo)
                .help(model.hasLogo ? "" : String(localized: "Add a logo to your site to show it in the code."))
            Picker("Shape", selection: $model.draft.moduleShape) {
                Text("Match my site").tag(QRCodeStyle.ModuleShape?.none)
                Text("Squares").tag(QRCodeStyle.ModuleShape?.some(.square))
                Text("Rounded").tag(QRCodeStyle.ModuleShape?.some(.rounded))
                Text("Dots").tag(QRCodeStyle.ModuleShape?.some(.dots))
            }
            TextField("Text under the code (optional)", text: callToAction)
            Toggle("Add UTM tags", isOn: Binding(
                get: { model.draft.utm != nil },
                set: { model.setTagsScans($0) }))
            if model.draft.utm != nil {
                TextField("Source", text: utmBinding(\.source))
                TextField("Medium", text: utmBinding(\.medium))
                TextField("Campaign", text: utmBinding(\.campaign))
                if !model.utmCampaigns.isEmpty {
                    Menu("Use a Saved UTM Code") {
                        ForEach(model.utmCampaigns) { campaign in
                            Button(campaign.campaign) { model.useCampaign(campaign) }
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 300)
    }

    private var preview: some View {
        Group {
            if let image = model.previewImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.none)
                    .aspectRatio(contentMode: .fit)
                    .accessibilityLabel(Text("QR code preview"))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary)
            }
        }
        .frame(width: 220, height: 260)
    }

    @ViewBuilder
    private var status: some View {
        if let failure = model.failureMessage {
            Label(failure, systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.status(.warning))
                .font(.callout)
        } else if model.canExport {
            Label(scanPassedText, systemImage: "checkmark.circle.fill")
                .labelStyle(.status(.success))
                .font(.callout)
        } else {
            ForEach(model.problemMessages, id: \.self) { message in
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.status(.warning))
                    .font(.callout)
            }
        }
    }

    private var scanPassedText: String {
        if let width = model.smallestPrintWidth {
            return String(localized: "This code scans correctly. Print it at least \(width) wide.")
        }
        return String(localized: "This code scans correctly.")
    }

    private var callToAction: Binding<String> {
        Binding(
            get: { model.draft.callToAction ?? "" },
            set: { model.draft.callToAction = $0.isEmpty ? nil : String($0.prefix(40)) })
    }

    private func utmBinding(_ keyPath: WritableKeyPath<QRCodeUTMTags, String>) -> Binding<String> {
        Binding(
            get: { model.draft.utm?[keyPath: keyPath] ?? "" },
            set: { model.draft.utm?[keyPath: keyPath] = $0 })
    }
}
