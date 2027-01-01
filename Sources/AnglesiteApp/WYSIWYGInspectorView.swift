import SwiftUI
import AnglesiteCore
import AnglesiteBridgeCore

/// The native inspector pane for a selected WYSIWYG block's typed props (#1588 Task 7, design doc
/// §4: "system controls: steppers, color wells with the system color panel, pop-up buttons").
struct WYSIWYGInspectorView: View {
    @Bindable var model: WYSIWYGInspectorModel

    /// Tab-walks-props' landing spot (#1616) — keyed by `WYSIWYGPropDescriptor.name`, which is
    /// unique per block (it's the prop name `Op.setProp` commits against), so it doubles as a
    /// stable `@FocusState` identity without a separate index.
    @FocusState private var focusedField: String?

    /// Whether a file prop's **Choose…** panel is open (#2366).
    @State private var isChoosingFile = false
    /// The file prop the open (or just-closed) panel is for. Kept apart from `isChoosingFile` and
    /// cleared only by the completion handler: `fileImporter` may set `isPresented` to `false`
    /// before it calls the handler, and the handler still needs to know which prop it was for.
    @State private var pendingFileDescriptor: WYSIWYGPropDescriptor?
    /// Whether the app asks before it takes a service's permission back (#2944).
    @State private var isConfirmingEmbedStop = false

    var body: some View {
        Form {
            suggestionSection()
            elementSection()
            // Words that are typed for one element must not stay in the field for the next one.
            MicrodataSection(model: model.microdata).id(model.blockId)
            licenseSection()
        }
        .formStyle(.grouped)
        .task(id: "\(model.blockId) \(model.microdata.pageVersion)") { await model.microdata.readSource() }
        .fileImporter(
            isPresented: $isChoosingFile,
            allowedContentTypes: pendingFileDescriptor?.fileKind?.contentTypes ?? []
        ) { result in
            guard let descriptor = pendingFileDescriptor else { return }
            pendingFileDescriptor = nil
            guard case .success(let url) = result else { return }
            Task { await model.chooseFile(at: url, for: descriptor) }
        }
        .sheet(item: Bindable(model.captions).subject) { subject in
            VideoCaptionsSheet(model: model.captions, subject: subject)
        }
        // Tab/Shift-Tab from the canvas (#1616): `KeyboardNavigation` posts the request across
        // the bridge into `model.controller.inspectorFocusRequest`; landing on the first/last
        // descriptor and clearing the request back to `nil` happens here, the one place that
        // already knows the descriptor order this Form rendered. A block with no editable props
        // has nothing to focus, so the request is cleared without moving focus — the canvas keeps
        // it, same as if Tab had never been pressed.
        .onChange(of: model.controller.inspectorFocusRequest) { _, request in
            guard let request else { return }
            defer { model.controller.inspectorFocusRequest = nil }
            switch request {
            case .forward: focusedField = model.descriptors.first?.name
            case .backward: focusedField = model.descriptors.last?.name
            }
        }
        // Escape from within any prop field returns focus to the canvas (#1616) — the block stays
        // selected throughout (`focusCanvas()`'s doc comment), so there's nothing else to restore.
        .onKeyPress(.escape) {
            model.controller.focusCanvas()
            return .handled
        }
    }

    /// What is selected, the fields that the owner can change, then the element's other attributes.
    private func elementSection() -> some View {
        Section {
            LabeledContent("Element") {
                HStack(spacing: 6) {
                    Text(verbatim: model.elementName)
                    if let tag = model.elementTag {
                        Text(verbatim: "<\(tag)>")
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(model.descriptors, id: \.name) { descriptor in
                control(for: descriptor)
            }
            ForEach(model.elementAttributes) { attribute in
                LabeledContent {
                    switch attribute.value {
                    case nil:
                        Text("None").foregroundStyle(.secondary)
                    case "":
                        Text("No value").foregroundStyle(.secondary)
                    case let value?:
                        Text(verbatim: value)
                            .textSelection(.enabled)
                            .lineLimit(4)
                            .help(Text(verbatim: value))
                    }
                } label: {
                    attributeLabel(attribute.name)
                }
            }
        }
    }

    /// An attribute's name in the owner's words where there is a common one, else as the HTML has it.
    private func attributeLabel(_ name: String) -> Text {
        switch name {
        case "id": Text("ID")
        case "class": Text("Class")
        case "title": Text("Title")
        case "lang": Text("Language")
        case "href": Text("Link")
        default: Text(verbatim: name)
        }
    }

    @ViewBuilder
    private func control(for descriptor: WYSIWYGPropDescriptor) -> some View {
        switch descriptor.kind {
        case .text:
            TextField(descriptor.label, text: Binding(
                get: { model.stringValue(for: descriptor.name) },
                set: { model.setString($0, for: descriptor.name) }))
                .focused($focusedField, equals: descriptor.name)
        case .number:
            let value = Binding(
                get: { model.number(for: descriptor) },
                set: { model.setNumber($0, for: descriptor.name) })
            LabeledContent(descriptor.label) {
                HStack(spacing: 4) {
                    TextField(descriptor.label, value: value, format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 72)
                        .focused($focusedField, equals: descriptor.name)
                    Stepper(descriptor.label, value: value, step: descriptor.step ?? 1)
                }
                .labelsHidden()
            }
        case .boolean:
            Toggle(descriptor.label, isOn: Binding(
                get: { model.boolValue(for: descriptor.name) },
                set: { model.setBool($0, for: descriptor.name) }))
                .focused($focusedField, equals: descriptor.name)
        case .color:
            colorControl(for: descriptor)
        case .enumeration:
            Picker(descriptor.label, selection: Binding(
                get: { model.choice(for: descriptor) },
                set: { model.setString($0, for: descriptor.name) })
            ) {
                ForEach(descriptor.enumOptions, id: \.self) { option in
                    Text(option).tag(option)
                }
            }
            .focused($focusedField, equals: descriptor.name)
        case .themeColor:
            themeColorControl(for: descriptor)
        case .file:
            fileControl(for: descriptor)
        case .language:
            LabeledContent(descriptor.label) {
                LanguagePicker(
                    tag: Binding(get: { model.stringValue(for: descriptor.name) }, set: { model.setLanguage($0, for: descriptor.name) }),
                    siteDefaultTag: model.siteLanguage)
                    .id(model.blockId)
                    .accessibilityLabel(descriptor.label)
            }
            .focused($focusedField, equals: descriptor.name)
        case .embedAddress:
            embedAddressControl(for: descriptor)
        case .imageDescription:
            imageDescriptionControl(for: descriptor)
        case .embedLoading:
            Picker(descriptor.label, selection: Binding(
                get: { model.choice(for: descriptor) },
                set: { model.setString($0, for: descriptor.name) })
            ) {
                Text("When the visitor scrolls to it").tag("scroll")
                Text("When the visitor presses a button").tag("button")
                Text("Never: show a link").tag("link")
            }
            .focused($focusedField, equals: descriptor.name)
            // The note under the address says why.
            .disabled(model.isEmbedRefused)
        }
    }

    /// The address of a live service (#2944), what the site may do with it, and what to do when it
    /// can't be used. The question about a new service is an alert, because it changes the whole site.
    private func embedAddressControl(for descriptor: WYSIWYGPropDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            embedField(for: descriptor)
            embedStatus
        }
        .alert(
            Text("Let your site show \(model.embedQuestion?.host ?? "")?"),
            isPresented: Binding(
                get: { model.embedQuestion != nil },
                set: { if !$0, model.embedQuestion != nil { model.cancelEmbedQuestion() } }),
            presenting: model.embedQuestion
        ) { address in
            Button("Allow") { Task { await model.allowEmbed(address) } }
            Button("Use a Link Instead") { Task { await model.linkEmbed(address) } }
            Button("Cancel", role: .cancel) { model.cancelEmbedQuestion() }
        } message: { address in
            Text("Visitors who scroll to this block connect to \(address.host). It gets their IP address and can set cookies. It can't read or change your page. You can stop this later in the inspector.")
        }
        .confirmationDialog(
            Text("Stop showing \(model.embedAddress?.host ?? "") on your site?"), isPresented: $isConfirmingEmbedStop
        ) {
            Button("Stop Allowing") { Task { await model.stopAllowingEmbed() } }
        } message: {
            Text("Each block that shows it becomes a link.")
        }
    }

    private func embedField(for descriptor: WYSIWYGPropDescriptor) -> some View {
        TextField(descriptor.label, text: $model.embedText)
            .focused($focusedField, equals: descriptor.name)
            .onSubmit { Task { await model.useEmbedText() } }
            .onChange(of: model.embedText) { old, new in
                // A paste is ready to use. Typed text waits for Return.
                guard new.count > old.count + 8 else { return }
                Task { await model.useEmbedText() }
            }
            .onChange(of: focusedField) { old, new in
                guard old == descriptor.name, new != descriptor.name else { return }
                Task { await model.useEmbedText() }
            }
    }

    /// What visitors get from the block now, and how to change it.
    @ViewBuilder private var embedStatus: some View {
        if let problem = model.embedProblem {
            embedNote(Text(problem))
        } else if model.isCheckingEmbed {
            embedNote(Text("Checking the address…"))
        } else if let host = model.embedAddress?.host {
            if model.isEmbedRefused {
                embedNote(Text("\(host) doesn't let other sites show this page, so visitors get a link. Look for Share or Embed on \(host), and paste that code."))
            } else if model.isEmbedLink {
                embedNote(Text("Visitors get a link to \(host)."))
                Button("Show It on the Page…") { Task { await model.showEmbed() } }
            } else if model.isEmbedAllowed {
                embedNote(Text("Your site can show \(host)."))
                Button("Stop Allowing…") { isConfirmingEmbedStop = true }
            } else {
                embedNote(Text("Visitors get a link, because your site can't show \(host) yet."))
                Button("Allow…") { Task { await model.showEmbed() } }
            }
        }
    }

    private func embedNote(_ text: Text) -> some View {
        text.font(.callout).foregroundStyle(.secondary)
    }

    /// A theme color prop: a pop-up button with the names Design Settings uses for the same colors.
    /// A notice below says when the color is hard to read on the one behind it.
    private func themeColorControl(for descriptor: WYSIWYGPropDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(descriptor.label, selection: Binding(
                get: { model.choice(for: descriptor) },
                set: { model.setString($0, for: descriptor.name) })
            ) {
                Text("Main color").tag(ThemeColorToken.primary.rawValue)
                Text("Accent color").tag(ThemeColorToken.accent.rawValue)
                Text("Page background").tag(ThemeColorToken.background.rawValue)
                Text("Card background").tag(ThemeColorToken.surface.rawValue)
                Text("Text").tag(ThemeColorToken.text.rawValue)
            }
            .focused($focusedField, equals: descriptor.name)
            if model.isHardToRead(descriptor) {
                Text("These letters are hard to read on this wall in the light or dark version of your site. Choose another color.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A file prop (#2366): the chosen file's name and a **Choose…** button. The app copies the
    /// file into the site and sets the prop, so no path is ever shown or typed. A notice below
    /// says, in owner terms, when the current file is missing or can't be used.
    @ViewBuilder
    private func fileControl(for descriptor: WYSIWYGPropDescriptor) -> some View {
        let status = model.fileStatus(for: descriptor.name)
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(descriptor.label) {
                HStack {
                    switch status {
                    case .onSite(let fileName), .missing(let fileName):
                        Text(fileName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    case .none, .notOnSite:
                        Text("None")
                            .foregroundStyle(.secondary)
                    }
                    Button("Choose…") {
                        pendingFileDescriptor = descriptor
                        isChoosingFile = true
                    }
                        .focused($focusedField, equals: descriptor.name)
                        .accessibilityLabel(Text("Choose \(descriptor.label)"))
                }
            }
            if let notice = model.fileChoiceProblems[descriptor.name] ?? Self.notice(for: status, kind: descriptor.fileKind) {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if descriptor.fileKind == .captions { captionsControl() }
            if model.isDrawing, descriptor.name == "src" {
                Button(status == .none ? LocalizedStringKey("New Drawing…") : LocalizedStringKey("Edit Drawing…")) {
                    Task { await model.controller.editDrawing(model.blockId) }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    /// The button that makes captions from the speech in the video, or opens the ones it has.
    @ViewBuilder
    private func captionsControl() -> some View {
        let captions = model.captions
        if captions.captionsFile != nil {
            Button("Edit Captions…") { Task { await captions.edit() } }
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else if captions.videoFile != nil {
            Text("If people speak in this video, add captions for visitors who can't hear it.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Draft Captions…") { Task { await captions.draft() } }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// What to tell the owner about a file prop's current value, or `nil` when there's nothing
    /// to say. Never mentions paths, folders or the site's security policy.
    static func notice(for status: WYSIWYGMediaFileStatus, kind: WYSIWYGMediaFileKind?) -> String? {
        switch status {
        case .none, .onSite:
            return nil
        case .missing:
            switch kind {
            case .audio: return String(localized: "This sound file isn't on your site yet. Choose a file.")
            case .video: return String(localized: "This video isn't on your site yet. Choose a file.")
            case .captions: return String(localized: "These captions aren't on your site yet. Choose a file.")
            case .image, nil: return String(localized: "This picture isn't on your site yet. Choose a file.")
            }
        case .notOnSite:
            return String(localized: "Your page can only use files that are on your site. Choose a file to add it.")
        }
    }

    /// Mirrors `ComponentStyleInspectorPane`'s ColorPicker-over-hex-text pattern
    /// (`ComponentStyleInspectorPane.swift:171-187`): the text field always works, and a
    /// `ColorPicker` (system color well) appears alongside it once the current value parses as a
    /// hex color. The leading `TextField` carries this descriptor's `@FocusState` identity — it's
    /// always present (the `ColorPicker` only shows once the value parses), so it's the one
    /// reachable landing spot for a Tab request onto a color prop.
    private func colorControl(for descriptor: WYSIWYGPropDescriptor) -> some View {
        let stringBinding = Binding(
            get: { model.stringValue(for: descriptor.name) },
            set: { model.setString($0, for: descriptor.name) })
        return HStack {
            TextField(descriptor.label, text: stringBinding)
                .focused($focusedField, equals: descriptor.name)
            if let color = CSSColor.parse(stringBinding.wrappedValue) {
                ColorPicker("", selection: Binding(
                    get: { color },
                    set: { stringBinding.wrappedValue = CSSColor.format($0) }))
                .labelsHidden()
            }
        }
    }

    /// What the image shows, or that it is decoration. With neither, the image has a note on the page.
    @ViewBuilder
    private func imageDescriptionControl(for descriptor: WYSIWYGPropDescriptor) -> some View {
        let description = model.imageDescription(for: descriptor.name)
        TextField(descriptor.label, text: Binding(
            get: { model.stringValue(for: descriptor.name) },
            set: { model.setImageDescription(ImageDescription(typed: $0), for: descriptor.name) }),
            prompt: Text("What the image shows"))
            .focused($focusedField, equals: descriptor.name)
            .disabled(description == .decoration)
        Toggle("This image is decoration", isOn: Binding(
            get: { description == .decoration },
            set: { model.setImageDescription($0 ? .decoration : .notWritten, for: descriptor.name) }))
            .help("Screen readers skip a decoration. Use this only for an image that says nothing.")
        if description == .notWritten {
            Text("People who can’t see this image don’t know what it shows yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The assistant's pending suggestion for this block (#2287), above the props it would change
    /// so the owner sees it before the field it fills. `.id` resets the card's Edit state when a
    /// different suggestion arrives.
    @ViewBuilder
    private func suggestionSection() -> some View {
        if let suggestion = model.controller.pendingSuggestion(for: model.blockId) {
            Section {
                SuggestionCard(
                    imageDescription: suggestion,
                    isBusy: model.controller.acceptingSuggestionIds.contains(suggestion.id),
                    onUse: { text in
                        Task { await model.controller.acceptSuggestion(suggestion, text: text) }
                    },
                    onDismiss: { model.controller.dismissSuggestion(suggestion) })
                    .id(suggestion.id)
            }
        }
    }

    /// The embedded-license section (#1672) — shown only when `model.licenseSectionState` is
    /// non-nil (an `img` block whose page doesn't suppress file-level licensing). The picker
    /// offers catalog licenses only, matching `InsertImageLicenseChoice` (resolved default 5:
    /// clearing to "none" is out of scope here).
    @ViewBuilder
    private func licenseSection() -> some View {
        if let state = model.licenseSectionState {
            Section("License") {
                switch state {
                case .disabled(let reason):
                    Text(reason)
                        .foregroundStyle(.secondary)
                case .unsupportedFormat:
                    Text("This file format doesn't support an embedded license.")
                        .foregroundStyle(.secondary)
                case .editable(let current, _, _):
                    if let current {
                        Text(current.name)
                    } else {
                        Text("No license embedded")
                            .foregroundStyle(.secondary)
                    }
                    // The binding's type is deliberately `String?`, not a fallback to
                    // `entries[0].id`: with no license embedded, `get` returning
                    // `entries[0].id` ("cc0-1.0") made SwiftUI believe CC0 was already selected
                    // — since `Picker` only calls `set` when the tag actually changes, tapping
                    // "CC0 1.0" from that state was a silent no-op (final review, #1672). `nil`
                    // matches none of the `ForEach` tags below, so the picker starts unselected
                    // and any tap genuinely changes the selection.
                    Picker("Change to", selection: Binding(
                        get: { LicenseCatalog.entry(for: current)?.id },
                        set: { id in
                            guard let id, let entry = LicenseCatalog.entries.first(where: { $0.id == id }) else { return }
                            model.setEmbeddedLicense(entry.ref)
                        })
                    ) {
                        ForEach(LicenseCatalog.entries) { entry in
                            Text(entry.name).tag(Optional(entry.id))
                        }
                    }
                }
            }
        }
    }
}
