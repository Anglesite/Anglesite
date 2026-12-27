import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

/// The Move from Mastodon assistant (Website ▸ Move from Mastodon…, #2671). The owner types the old
/// handle, signs in, confirms once, and presses one button on the old server.
///
/// Closing the sheet never stops the move: `MastodonMoveModel` goes on while the site is open.
struct MastodonMoveSheetView: View {
    @Bindable var model: MastodonMoveModel
    /// Whether the owner opened or closed the exported-file part. `nil` until they do: it then opens
    /// by itself for a server that lets no app sign in.
    @State private var showsExportedFile: Bool?
    @State private var isChoosingFile = false
    @State private var fileUnreadable = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: String(localized: "Move from Mastodon"), subtitle: subtitle) {
                Image(systemName: "person.2.wave.2")
                    .foregroundStyle(.blue)
                    .font(.title2)
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                content
                if let failure = model.failure {
                    FailureNote(
                        failure: MastodonMoveFailure.copy(
                            for: failure, oldHandle: model.record?.oldHandle, siteHandle: model.siteHandle),
                        font: .callout)
                }
                if model.signOutFailed { signOutNote }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            footer
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let contents = try? String(contentsOf: url, encoding: .utf8) {
                fileUnreadable = false
                model.useExportedFile(contents)
            } else {
                fileUnreadable = true
            }
        }
    }

    private var subtitle: String {
        switch model.step {
        case .start, .reading: String(localized: "Step 1 of 4: your old account")
        case .review, .preparing: String(localized: "Step 2 of 4: get your site ready")
        case .ready: String(localized: "Step 3 of 4: start the move")
        case .following: String(localized: "Step 4 of 4: after the move")
        case .finished: String(localized: "The move is finished")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .start: start
        case .reading: progress("Reading your old account…")
        case .review: review
        case .preparing(let part): preparing(part)
        case .ready: ready
        case .following, .finished: afterwards
        }
    }

    // MARK: - Step 1

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your followers can move to your site. Anglesite prepares your site, checks it, and then follows the same accounts for you.")
            TextField("@you@mastodon.social", text: $model.oldHandle)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Your old account")
                .accessibilityIdentifier(AXID.mastodonMoveHandle)
                .onSubmit { connect() }
            Text("You sign in on your old server's own page, and Anglesite never sees your password. It can only read your profile and the list of accounts you follow. It signs out as soon as it has read them.")
                .font(.caption)
                .foregroundStyle(.secondary)
            DisclosureGroup("If your server doesn't let Anglesite sign in", isExpanded: showsFile) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Enter your old account above. On your old server, go to Preferences ▸ Import and export ▸ Data export, and download the file next to Follows. Then choose that file here.")
                    Button("Choose File…") { isChoosingFile = true }
                        .disabled(!hasHandle)
                    if fileUnreadable {
                        StatusLabel("Anglesite couldn't read that file. Download it again, then choose the new one.", tone: .danger)
                    }
                }
                .font(.caption)
                .padding(.top, 4)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var hasHandle: Bool {
        !model.oldHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsFile: Binding<Bool> {
        Binding(
            get: {
                if let showsExportedFile { return showsExportedFile }
                return switch model.failure {
                case .signInNotOffered, .noAccountsInFile: true
                default: false
                }
            },
            set: { showsExportedFile = $0 })
    }

    private func connect() {
        guard hasHandle else { return }
        model.connect()
    }

    // MARK: - Step 2

    private var review: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let handle = model.siteHandle {
                Text("Your followers will move from \(model.record?.oldHandle ?? "") to **\(handle)**. This new handle can't change after people follow you.")
            }
            if model.record?.profile != nil {
                Toggle(isOn: $model.copiesProfile) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Copy my profile")
                        Text("Your picture, banner, bio and links replace the ones on your site's profile.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier(AXID.mastodonMoveCopyProfile)
            }
            if let count = model.record?.follows.count, count > 0 {
                Toggle(isOn: $model.followsAgain) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("^[Follow \(count) account](inflect: true) again after the move")
                        Text("These are the accounts you follow now. Your site asks each one after the move. If one doesn't answer, your site asks one more time, a day later.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier(AXID.mastodonMoveFollowAgain)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("You can't undo a move").font(.headline)
                Text("If you cancel it later, your followers don't come back to your old account.")
                Text("You must wait 30 days before you can move your old account again.")
                Text("Your old posts stay on your old server.")
            }
            Text("Next, Anglesite publishes your site and checks it. Nothing moves until you start the move yourself.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func preparing(_ part: MastodonMoveModel.Preparation) -> some View {
        switch part {
        case .saving: progress("Adding your old account to your site…")
        case .publishing: progress("Publishing your site…")
        case .checking: progress("Checking that your live site is ready…")
        }
    }

    // MARK: - Step 3

    private var ready: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isChecking {
                progress("Checking one more time…")
            } else if model.failure == nil {
                Label("Your site is ready for the move.", systemImage: "checkmark.circle.fill")
                    .labelStyle(.status(.success))
            }
            Text("Mastodon lets only you start the move, on your old server:")
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Click Open Move Page. Anglesite copies your new handle, \(model.siteHandle ?? "").")
                Text("2. Paste the handle into the first field.")
                Text("3. Enter the password of your old account, and click Move Followers.")
            }
            Text(model.needsWordOfMove
                ? "You can't undo this. Your old server doesn't tell Anglesite when your account has moved, so click My Account Has Moved after step 3."
                : "You can't undo this. Anglesite sees when your account has moved, and goes on by itself.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Step 4

    private var afterwards: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Your account has moved.", systemImage: "checkmark.circle.fill")
                .labelStyle(.status(.success))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                if let arrived = model.followersArrived {
                    count("New followers", arrived)
                }
                if model.record?.followsAgain == true {
                    count("Accounts you follow again", follows { $0 == .accepted })
                    count("Waiting for an answer", follows { $0 == .sent || $0 == .sentAgain })
                    if model.step == .following { count("Not asked yet", follows { $0 == .waiting }) }
                }
            }
            if model.step == .following {
                Text("This can take a day or more. Anglesite goes on while this site is open, and starts again at the same place the next time you open it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if model.record?.followsAgain == true, let left = model.record?.unanswered, !left.isEmpty {
                DisclosureGroup("These accounts haven't accepted yet") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(left) { follow in
                                Text(verbatim: "@\(follow.handle)")
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                    .font(.callout)
                }
            }
            oldServer
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - The old server

    @ViewBuilder
    private var oldServer: some View {
        switch model.oldServer {
        case .needed:
            Text("Keep your old account and its server on for now. When your site has asked every account, you see here how long the move needs them.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .neededUntil(let day):
            Text("Keep your old account and its server on until \(day, format: Self.day). The servers of your followers still look there.")
            closing(from: day)
        case .notNeeded(let day):
            Text("Since \(day, format: Self.day), the move doesn't need your old account or its server.")
            closing(from: day)
        }
    }

    private static let day = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day().year()

    /// What to do before the old server stops (#2696). The app does none of it: it can't see who runs
    /// the server, and the last step can't be undone.
    private func closing(from day: Date) -> some View {
        DisclosureGroup("Close your old server") {
            // The sheet itself doesn't scroll, so this list must, on a small screen.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This is only for you if you run or rent your old server. If someone else runs it, you have nothing to stop.")
                    Text("1. Wait until \(day, format: Self.day).")
                    Text("2. Download your archive. On your old server, go to Preferences ▸ Import and export ▸ Data export. Make a backup of the server too. Your old posts are only there, and you can't get them later.")
                    Text("To keep your public posts online, choose Website ▸ Keep Old Mastodon Posts…, and add that archive to your site.")
                        .padding(.leading, 16)
                    Text("3. On your site, change the links to your old account.")
                    oldAccountLinks
                    Text("4. Stop the server. If you only stop it, other servers keep their copies of your old posts.")
                    Text("To ask other servers to delete those copies, first run tootctl self-destruct, or ask your host to do it. It deletes every account on your old server, and you can't undo it. Keep the server on until it is done.")
                    Text("Don't use the address of your old server for a new Fediverse server. Anglesite doesn't stop your server or cancel its plan.")
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 300)
            .padding(.top, 4)
        }
        .accessibilityIdentifier(AXID.mastodonMoveCloseServer)
    }

    @ViewBuilder
    private var oldAccountLinks: some View {
        Group {
            if let links = model.oldAccountLinks {
                if links.isEmpty {
                    Text("Anglesite found none in your site's pages and files.")
                } else {
                    Text("Anglesite found your old account in these places, and doesn't change them:")
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(links, id: \.self) { Text(Self.name(of: $0)).textSelection(.enabled) }
                    }
                }
                if model.articlesAreInEmDash {
                    Text("Anglesite can't look in your articles in EmDash. Search for your old account there.")
                }
            } else {
                progress("Looking for your old account on your site…")
            }
        }
        .padding(.leading, 16)
    }

    private static func name(of link: OldAccountLink) -> String {
        switch link {
        case .page(address: "/"): String(localized: "Home page")
        case .page(let address): address
        case .profile: String(localized: "Your profile")
        case .settings: String(localized: "Website settings")
        case .redirects: String(localized: "Redirects")
        case .component(let name): String(localized: "\(name) (component)")
        case .file(let name): name
        }
    }

    private func follows(_ isCounted: (MastodonFollow.State) -> Bool) -> Int {
        model.record?.follows.count { isCounted($0.state) } ?? 0
    }

    private func count(_ title: LocalizedStringKey, _ value: Int) -> some View {
        GridRow {
            Text(title)
            Text(value, format: .number).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Shared parts

    private var signOutNote: some View {
        Label(
            "Anglesite couldn't sign out of your old server. There, go to Preferences ▸ Account ▸ Authorized apps, and remove Anglesite.",
            systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func progress(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(title)
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack {
            Button("Close") { model.isPresented = false }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if model.canStartOver {
                Button("Start Over") { model.startOver() }
                    .disabled(model.isChecking)
            }
            switch model.step {
            case .start:
                Button("Sign In…") { connect() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasHandle || !canStart)
                    .accessibilityIdentifier(AXID.mastodonMoveSignIn)
            case .review:
                Button("Publish and Check") { model.confirm() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AXID.mastodonMoveConfirm)
            case .ready:
                if model.canPublishAgain {
                    Button("Publish Again") { model.publishAgain() }
                }
                if model.needsWordOfMove {
                    Button("My Account Has Moved") { model.accountHasMoved() }
                        .disabled(model.isChecking)
                }
                Button("Open Move Page") { model.openMovePage() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isChecking)
                    .accessibilityIdentifier(AXID.mastodonMoveOpenPage)
            case .following, .finished:
                if model.canFollowAgain {
                    Button("Try Again") { model.followAgainNow() }
                }
            case .reading, .preparing:
                EmptyView()
            }
        }
        .padding(16)
    }

    private var canStart: Bool {
        switch model.failure {
        case .siteNotPublished, .hostNotSupported: false
        default: true
        }
    }
}
