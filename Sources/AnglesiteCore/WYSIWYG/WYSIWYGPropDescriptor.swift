import Foundation

/// Which native system control a block prop's inspector row uses (design doc §4: "typed block
/// props using system controls: steppers, color wells with the system color panel, pop-up
/// buttons"). Real prop schemas will come from #1222's CEM-aligned theme manifest once it exists;
/// until then, `WYSIWYGBlockPaletteEntry.props` (Task 5) carries a small static stand-in built
/// from this vocabulary, same "interim, not a fake final answer" posture PR1 took for the block
/// palette itself.
public enum WYSIWYGPropEditorKind: String, Codable, Equatable, Sendable {
    case text
    case number
    case boolean
    case color
    case enumeration = "enum"
    /// One of the site's own theme colors, stored by its ``ThemeColorToken`` name. The control
    /// offers no free color, so the block always follows the theme.
    case themeColor
    /// A file the owner chooses (#2366): a **Choose…** button and the current file's name. Which
    /// files, and where the copy goes, comes from the descriptor's `fileKind`.
    case file
    /// The address of another company's service (#2944): the owner pastes an address or an embed code,
    /// and allows the service once for the site.
    case embedAddress
    /// When that service loads: as the visitor scrolls to it, or after they press a button.
    case embedLoading
    /// A language, as its tag. Not set, it is the site's own.
    case language
    /// What an image shows, or that it is decoration (``ImageDescription``).
    case imageDescription
}

/// One editable prop on a block kind, and how to render/commit it. `enumOptions` is only
/// meaningful for `.enumeration` — the fixed set of allowed string values a pop-up button offers.
/// `fileKind` is only meaningful for `.file` — which files the owner may choose for it.
/// `defaultValue` is what the component uses while the prop isn't set, so that a pop-up button shows
/// the real choice and not an empty one. `readableOn` is only meaningful for `.themeColor`: the name
/// of the prop that holds the color behind this one, for the contrast notice. `step` is only meaningful
/// for `.number`: how much one press of the stepper changes it.
public struct WYSIWYGPropDescriptor: Codable, Equatable, Sendable {
    public let name: String
    public let label: String
    public let kind: WYSIWYGPropEditorKind
    public let enumOptions: [String]
    public let fileKind: WYSIWYGMediaFileKind?
    public let defaultValue: String?
    public let readableOn: String?
    public let step: Double?

    public init(
        name: String, label: String, kind: WYSIWYGPropEditorKind, enumOptions: [String] = [],
        fileKind: WYSIWYGMediaFileKind? = nil, defaultValue: String? = nil, readableOn: String? = nil,
        step: Double? = nil
    ) {
        self.name = name
        self.label = label
        self.kind = kind
        self.enumOptions = enumOptions
        self.fileKind = fileKind
        self.defaultValue = defaultValue
        self.readableOn = readableOn
        self.step = step
    }

    /// A `.file` prop that takes files of `fileKind`.
    public static func file(name: String, label: String, fileKind: WYSIWYGMediaFileKind) -> Self {
        Self(name: name, label: label, kind: .file, fileKind: fileKind)
    }
}
