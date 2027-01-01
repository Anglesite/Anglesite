import Foundation

/// The guest's copy of a site when it stays from one open to the next, as on Windows (#569).
///
/// On the Mac and on Linux each open starts with an empty guest, and `git clone` fills it. On
/// Windows the copy is on a disk of its own, because a large site takes minutes to copy and to
/// install. So each open there brings the old copy to what the site is now, and throws away what
/// else is in it: the host's `Source/` is the site, and the copy is never more than a copy.
public enum KeptSiteCopy {
    /// The guest command that makes the copy equal to the site's last commit. It clones the site when
    /// there is no copy yet, or when the old one can't be used, such as after a clone that stopped
    /// halfway.
    ///
    /// It keeps the installed packages and Astro's own cache, which make the next start fast.
    ///
    /// - Parameters:
    ///   - share: Where the guest sees the host's repository.
    ///   - siteDirectory: Where the copy is.
    ///   - ref: What to check out, or `HEAD` for the branch that the host has now.
    /// - Returns: The command, for a guest that has just started.
    public static func prepareArgv(share: String, siteDirectory: String, ref: String) -> [String] {
        ["sh", "-c", prepareScript, "anglesite-copy", share, siteDirectory, ref, PublishCheckout.root]
    }

    /// Git refuses a repository that belongs to another user, which the host's does in the guest. Its
    /// answer to a fetch comes from a second git, which reads this setting from the user's file only.
    ///
    /// A guest that stops in the middle of a git command leaves that command's lock.
    ///
    /// The clone is `--shared`: it reads the site's history from the host's repository, and doesn't
    /// copy it. The photos of a large site are then on the disk one time less, and git has nothing to
    /// pack in the guest. When the host's repository no longer has something that the copy needs, the
    /// update fails, and the next clone is right again.
    private static let prepareScript = """
        share=$1 site=$2 ref=$3 publish=$4
        export HOME="${HOME:-/root}"
        git config --global --add safe.directory "$share" && git config --global --add safe.directory "$share/.git" || exit 1
        rm -rf "$publish"
        update() {
          cd "$site" 2>/dev/null && [ -d .git ] && rm -f .git/*.lock && git remote set-url origin "$share" &&
          git fetch -q --prune origin && git remote set-head origin --auto >/dev/null &&
          branch=$(git symbolic-ref --short refs/remotes/origin/HEAD) &&
          git checkout -q -f -B "${branch#origin/}" "$branch" && git clean -ffdxq -e /node_modules -e /.astro
        }
        if update; then echo "brought the copy of the site up to date"
        else
          cd / && rm -rf "$site" && git clone -q --shared "$share" "$site" && cd "$site" || exit 1
          echo "copied the site"
        fi
        [ "$ref" = HEAD ] || git checkout -q -f "$ref"
        """

    /// The shell command that installs the site's packages, unless the copy has the packages of this
    /// same lockfile already.
    ///
    /// `anglesite-hydrate` can't tell that by itself: it starts esbuild with Node, and esbuild's own
    /// install has put a Linux program in that file. So it would install everything again.
    static func installScript(siteDirectory: String, hydrate: String = "/usr/local/bin/anglesite-hydrate") -> String {
        "cd \(siteDirectory) && { cmp -s package-lock.json \(marker) || "
            + "{ rm -rf node_modules && \(hydrate) \(siteDirectory) && cp package-lock.json \(marker); }; }"
    }

    /// The lockfile that the installed packages are from. The last step of an install writes it.
    private static let marker = "node_modules/.anglesite-lock"
}
