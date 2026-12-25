/// Owner-facing wording for dependency-sync outcomes, shared by the site-open notice
/// (`SiteOpenUpdateNotice`) and the Security Reports fix sheet. Framed around consequences to
/// the site — never around semver ranges or `package.json` mechanics: the owner came here to
/// publish a website, not to adjudicate a dependency graph (owner decision D1).
public enum DependencySyncCopy {
    /// Copy for one held-back bump (#1440): names the site's own packages that don't work with
    /// the newer version, and says the app is keeping the current one.
    public static func heldCopy(for held: DependencyHeldUpdate) -> String {
        let verb = held.blockers.count == 1 ? "doesn't" : "don't"
        return "This site also uses \(list(held.blockers)), which \(verb) work with the newer \(held.offer.name). "
            + "Updating \(held.offer.name) now would stop parts of this site from working, so "
            + "Anglesite is keeping it as it is."
    }

    /// Copy for one package that wasn't added (#2776): names the site's own packages that it
    /// doesn't work with, what adding it would have done, and what the site can't do without it.
    public static func heldCopy(for held: DependencyHeldAddition) -> String {
        let names = list(held.blockers)
        return "Anglesite didn't add \(held.offer.name), because it doesn't work with this site's version of "
            + "\(names). With both, the site's preview couldn't open."
            + (StaticSiteWorker.publishPackages.contains(held.offer.name)
                ? " Until the site has another version of \(names), Anglesite can't publish its server code." : "")
    }

    /// The names of `blockers` as they read in a sentence.
    private static func list(_ blockers: [DependencyPeerBlocker]) -> String {
        let names = blockers.map(\.dependentName)
        switch names.count {
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + ", and \(names.last ?? "")"
        }
    }
}
