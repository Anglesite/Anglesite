import SwiftUI
import AnglesiteCore

/// Asks whether the Worker that already has the site's name is this site (#2685), when it can be:
/// it stores what a site made here stores, the site was published before, or it comes from elsewhere
/// (#2771). A yes publishes to it and keeps its data. A no gives the site a free name, as
/// `DeployModel` does by itself for a new site (#2291). No button is the default one: a yes replaces
/// a live site, and a no can leave the site's own data behind.
struct WorkerTakeoverSheetView: View {
    let model: DeployModel
    let question: DeployModel.WorkerTakeoverQuestion

    @State private var accountAddress = ""
    @State private var findingAccount = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Is “\(question.workerName)” this site?")
                    .font(.headline)
                Text("Your Cloudflare account already has a site with this name.")
                    .foregroundStyle(.secondary)
                if case .offer(let offer) = question, !offer.worker.hostnames.isEmpty {
                    Text("Its address: \(offer.worker.hostnames.formatted(.list(type: .and)))")
                        .foregroundStyle(.secondary)
                }
            }

            switch question {
            case .offer(let offer):
                if let problem = offer.worker.problem {
                    Text(Self.explanation(of: problem))
                } else {
                    consequencesList(offer)
                    if case .notFound(_?) = offer.fediverseAccount { accountFinder }
                }
            case .unreadable:
                Text("Anglesite couldn't read what that site stores, so nothing was published. If it's this site, try again. With a new name, what it stores stays behind.")
            }

            if let error = model.workerTakeoverError {
                StatusLabel(error.summary, tone: .danger)
                    .font(.footnote)
                if let detail = error.detail { FailureDetailsView(detail: detail) }
            }

            HStack {
                Spacer()
                Button("Cancel") { model.cancelWorkerTakeover() }
                    .keyboardShortcut(.cancelAction)
                Button("Use a New Name") {
                    Task { await model.publishUnderNewNameInstead() }
                }
                switch question {
                case .offer(let offer) where offer.worker.problem == nil:
                    Button("Publish to This Site") {
                        Task { await model.publishToExistingWorker() }
                    }
                case .offer:
                    EmptyView()
                case .unreadable:
                    Button("Try Again") { model.retryAfterWorkerTakeover() }
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 480)
    }

    private func consequencesList(_ offer: WorkerTakeoverOffer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("If it is, Anglesite can publish to it:")
            ForEach(Self.consequences(of: offer), id: \.self) { consequence in
                Label {
                    Text(consequence)
                } icon: {
                    Image(systemName: "circle.fill").font(.caption2).imageScale(.small)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    /// Where the owner says which account to keep, when the app didn't find it by itself.
    private var accountFinder: some View {
        HStack {
            TextField("Address or handle of its Fediverse account", text: $accountAddress)
                .textFieldStyle(.roundedBorder)
                .onSubmit(find)
            Button("Find Account", action: find)
                .disabled(accountAddress.trimmingCharacters(in: .whitespaces).isEmpty || findingAccount)
        }
    }

    private func find() {
        guard !findingAccount else { return }
        findingAccount = true
        Task {
            await model.findFediverseAccount(accountAddress)
            findingAccount = false
        }
    }

    static func explanation(of problem: ExistingWorker.Problem) -> String {
        switch problem {
        case .severalDatabases:
            String(localized: "Anglesite can't publish to it, because its features keep their data in more than one database. With a new name, that site stays as it is.")
        case .objectsNotKept:
            String(localized: "Anglesite can't publish to it, because it stores data in a way that Anglesite can't keep. With a new name, that site stays as it is.")
        }
    }

    /// What a yes changes, one sentence or two for each part that the owner or a visitor notices.
    static func consequences(of offer: WorkerTakeoverOffer) -> [String] {
        var lines = [String(localized: "This site replaces what visitors see there now. What it stores is kept.")]
        if !offer.stoppingFeatures.isEmpty {
            lines.append(String(localized: "These features stop until you turn them on for this site: \(offer.stoppingFeatures.formatted(.list(type: .and)))."))
        }
        switch offer.fediverseAccount {
        case .none: break
        case .found(let account) where offer.isFediverseOn:
            lines.append(String(localized: "Its Fediverse account @\(account.username) keeps its followers, and gets a new signing key. Mastodon accepts the new key by itself. Other kinds of servers haven't been checked."))
        case .found(let account):
            lines.append(String(localized: "Its Fediverse account @\(account.username) doesn't answer until you turn on ActivityPub for this site. Its followers are kept."))
        case .notFound(let address?):
            lines.append(String(localized: "It has a Fediverse account, but not at \(address). Tell Anglesite where it is, or the people who follow it won't follow this site."))
        case .notFound(nil):
            lines.append(String(localized: "It has a Fediverse account, and Anglesite can't check that its followers will follow this site."))
        }
        if offer.replacesWebdavPasswords {
            lines.append(String(localized: "Passwords you made for opening its files in other apps stop working, so make new ones."))
        }
        lines.append(String(localized: "Anything else that its current code does stops."))
        return lines
    }
}

#Preview("Offer") {
    WorkerTakeoverSheetView(
        model: DeployModel(),
        question: .offer(WorkerTakeoverOffer(
            worker: ExistingWorker(name: "my-site", hostnames: ["example.com", "www.example.com"]),
            fediverseAccount: .notFound(address: "https://example.com/users/site"), isFediverseOn: true,
            stoppingFeatures: ["Micropub", "WebSub"])))
}

#Preview("Problem") {
    WorkerTakeoverSheetView(
        model: DeployModel(),
        question: .offer(WorkerTakeoverOffer(worker: ExistingWorker(name: "my-site", problem: .severalDatabases))))
}

#Preview("Unreadable") {
    WorkerTakeoverSheetView(model: DeployModel(), question: .unreadable(name: "my-site"))
}
