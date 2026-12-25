import SwiftUI
import AnglesiteCore

/// Asks whether the Worker that already has the site's name is this site (#2685), when it can be:
/// it stores what a site made here stores, or the site was published before. A yes publishes to it
/// and keeps its data. A no gives the site a free name, as `DeployModel` does by itself for a new
/// site (#2291). No button is the default one: a yes replaces a live site.
struct WorkerTakeoverSheetView: View {
    let model: DeployModel
    let offer: WorkerTakeoverOffer

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Is “\(offer.worker.name)” this site?")
                    .font(.headline)
                Text("Your Cloudflare account already has a site with this name.")
                    .foregroundStyle(.secondary)
                if !offer.worker.hostnames.isEmpty {
                    Text("Its address: \(offer.worker.hostnames.formatted(.list(type: .and)))")
                        .foregroundStyle(.secondary)
                }
            }

            if let problem = offer.worker.problem {
                Text(Self.explanation(of: problem))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("If it is, Anglesite can publish to it:")
                    ForEach(consequences, id: \.self) { consequence in
                        Label {
                            Text(consequence)
                        } icon: {
                            Image(systemName: "circle.fill").imageScale(.small).font(.caption2)
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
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
                if offer.worker.problem == nil {
                    Button("Publish to This Site") {
                        Task { await model.publishToExistingWorker() }
                    }
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 480)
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
    private var consequences: [String] {
        var lines = [String(localized: "This site replaces what visitors see there now. What it stores is kept.")]
        switch offer.fediverseAccount {
        case .none: break
        case .found(_, let username):
            lines.append(String(localized: "Its Fediverse account @\(username) keeps its followers, and gets a new signing key. Mastodon accepts the new key by itself. Other kinds of servers haven't been checked."))
        case .notFound(let address?):
            lines.append(String(localized: "It has a Fediverse account, but not at \(address), where this site puts one. If you continue, the people who follow it don't follow this site. To keep them, click Cancel and set AP_ACTOR_SLUG in the site's settings file to the last part of the account's address."))
        case .notFound(nil):
            lines.append(String(localized: "It has a Fediverse account, and Anglesite can't check that its followers will follow this site."))
        }
        if !offer.stoppingFeatures.isEmpty {
            lines.append(String(localized: "These features stop until you turn them on for this site: \(offer.stoppingFeatures.formatted(.list(type: .and)))."))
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
        offer: WorkerTakeoverOffer(
            worker: ExistingWorker(name: "my-site", hostnames: ["example.com", "www.example.com"]),
            fediverseAccount: .found(slug: "me", username: "me"), stoppingFeatures: ["Micropub", "WebSub"]))
}

#Preview("Problem") {
    WorkerTakeoverSheetView(
        model: DeployModel(), offer: WorkerTakeoverOffer(worker: ExistingWorker(name: "my-site", problem: .severalDatabases)))
}
