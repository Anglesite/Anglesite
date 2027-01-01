/// The setup that a Windows PC needs one time before it can show a preview (#569): a part of Windows
/// that runs Linux containers. This is what the window shows in the place of the preview meanwhile.
///
/// Plain strings, not `String(localized:)`, as in ``ShellFailureCopy``.
public enum PreviewSetup: Equatable, Sendable {
    /// The part is off. `declined`: an administrator was asked, and said no.
    case turnOn(declined: Bool = false)
    /// Microsoft's installer runs.
    case turningOn
    /// The part comes on with the next start of Windows.
    case restart
    /// Microsoft's installer stopped with an error.
    case failed
    /// Windows has a newer kind of these containers than this version of the app can use.
    case appTooOld

    /// What Windows said about the PC.
    public enum Check: Equatable, Sendable {
        case ready, partsMissing, appTooOld
    }

    /// How Microsoft's installer ended.
    public enum Installation: Equatable, Sendable {
        case done, needsRestart, declined, failed
    }

    /// What to show after a check, or `nil` when a site can open.
    ///
    /// - Parameters:
    ///   - check: The answer of Windows.
    ///   - installation: The end of the installer, when this is the check after it.
    public init?(_ check: Check, after installation: Installation? = nil) {
        switch (check, installation) {
        case (.ready, _): return nil
        case (.appTooOld, _): self = .appTooOld
        case (.partsMissing, nil): self = .turnOn()
        case (.partsMissing, .declined): self = .turnOn(declined: true)
        case (.partsMissing, .failed): self = .failed
        case (.partsMissing, .done), (.partsMissing, .needsRestart): self = .restart
        }
    }

    /// The large line.
    public var heading: String {
        switch self {
        case .turnOn: "Get This PC Ready for Previews"
        case .turningOn: "Turning On Linux Containers…"
        case .restart: "Restart This PC"
        case .failed, .appTooOld: "This PC Cannot Show Previews Yet"
        }
    }

    /// The text below ``heading``.
    public var explanation: String {
        switch self {
        case .turnOn(let declined):
            (declined ? "An administrator did not agree, so nothing changed.\n\n" : "")
                + "Anglesite shows your real site while you edit it. For this, it uses a part of Windows that is off on this PC: Windows Subsystem for Linux.\n\nWindows asks for an administrator. After that, the PC usually needs one restart."
        case .turningOn: "Microsoft's installer runs now. It can take some minutes."
        case .restart:
            "The new part of Windows starts after a restart. Save your work in your other apps first. Anglesite opens again after you sign in."
        case .failed:
            "Microsoft's installer did not finish. Your site is unchanged.\n\nCheck your internet connection, then try again. On a PC of an organization, an administrator can have turned this off."
        case .appTooOld: "Your site is unchanged. Update Anglesite, then open the site again."
        }
    }

    /// What the owner can do, the first one first.
    public var actions: [Action] {
        switch self {
        case .turnOn: [.turnOn, .copyForAdministrator]
        case .turningOn: []
        case .restart: [.restart, .checkAgain]
        case .failed: [.turnOn, .copyForAdministrator, .checkAgain]
        case .appTooOld: [.checkAgain]
        }
    }

    /// A button below the text.
    public enum Action: Equatable, Sendable {
        case turnOn, copyForAdministrator, restart, checkAgain

        /// The words on the button.
        public var title: String {
            switch self {
            case .turnOn: "Turn On"
            case .copyForAdministrator: "Copy for My Administrator"
            case .restart: "Restart Now"
            case .checkAgain: "Check Again"
            }
        }
    }

    /// The text for a person who has the administrator's rights.
    public static let administratorText = """
        Anglesite needs Windows Subsystem for Linux on this PC, to show a website while it is edited. It \
        needs no Linux system. To turn it on, open Terminal as an administrator and run these two commands. \
        Then restart the PC.

        wsl --install --no-distribution
        wsl --update

        Microsoft describes it here: https://learn.microsoft.com/windows/wsl/install
        """
}
