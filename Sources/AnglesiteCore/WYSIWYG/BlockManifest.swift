import Foundation

/// The site's own list of the blocks that an owner can add: `blocks.manifest.json` in its `Source/`
/// folder (#2831). The sidecar reads the same file to write a block's import, so a block that isn't in
/// it can't be added.
public struct BlockManifest: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        /// The component's file, such as `src/components/Callout.astro`.
        public var path: String
        /// The component's name in a page's source.
        public var componentName: String
        public var kind: BlockKind
        /// What the owner calls it. Also what the sidecar finds it by.
        public var name: String
        public var details: String
        public var props: [WYSIWYGPropDescriptor]
        /// Whether other blocks can be in it.
        public var holdsBlocks: Bool

        public init(
            path: String, componentName: String, kind: BlockKind = .astro, name: String, details: String = "",
            props: [WYSIWYGPropDescriptor] = [], holdsBlocks: Bool = false
        ) {
            self.path = path
            self.componentName = componentName
            self.kind = kind
            self.name = name
            self.details = details
            self.props = props
            self.holdsBlocks = holdsBlocks
        }
    }

    public static let fileName = "blocks.manifest.json"

    public var blocks: [Block]

    public init(blocks: [Block]) {
        self.blocks = blocks
    }

    /// Reads the manifest of the site at `siteDirectory`. A site with none has no blocks of its own.
    public static func load(siteDirectory: URL) throws -> BlockManifest {
        let url = siteDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return BlockManifest(blocks: []) }
        return try BlockManifest(data: Data(contentsOf: url))
    }

    /// An owner can edit the file, so an entry with no path, name or component is left out, and the
    /// second of two with the same name too, because the sidecar can't tell them apart.
    public init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        var names = Set<String>()
        blocks = file.modules.compactMap { entry in
            guard let entry = entry.module, !entry.name.isEmpty, names.insert(entry.name).inserted else { return nil }
            return Block(
                path: entry.path, componentName: entry.export, kind: entry.kind == "custom-element" ? .customElement : .astro,
                name: entry.name, details: entry.description ?? "",
                props: (entry.propEditors ?? []).compactMap(\.descriptor),
                holdsBlocks: entry.slots?.contains("default") == true)
        }
    }

    private struct File: Decodable {
        var modules: [Entry]
    }

    /// One bad entry must not lose the others.
    private struct Entry: Decodable {
        var module: Module?

        init(from decoder: Decoder) throws {
            module = try? Module(from: decoder)
        }
    }

    private struct Module: Decodable {
        var path: String
        var export: String
        var name: String
        var kind: String?
        var description: String?
        var propEditors: [PropEditor]?
        var slots: [String]?
    }

    private struct PropEditor: Decodable {
        var prop: String
        var editor: String
        var options: [String]?

        var descriptor: WYSIWYGPropDescriptor? {
            let label = Self.label(for: prop)
            switch editor {
            case "text", "richtext": return .init(name: prop, label: label, kind: .text)
            case "number": return .init(name: prop, label: label, kind: .number)
            case "boolean": return .init(name: prop, label: label, kind: .boolean)
            case "color": return .init(name: prop, label: label, kind: .color)
            case "select": return .init(name: prop, label: label, kind: .enumeration, enumOptions: options ?? [])
            default:
                return WYSIWYGMediaFileKind(rawValue: editor).map { .file(name: prop, label: label, fileKind: $0) }
            }
        }

        /// `imageAlt` reads as "Image Alt".
        private static func label(for prop: String) -> String {
            var label = ""
            for character in prop {
                if character == "-" || character == "_" {
                    label.append(" ")
                } else {
                    if character.isUppercase, label.last?.isLowercase == true { label.append(" ") }
                    label.append(label.isEmpty || label.last == " " ? Character(character.uppercased()) : character)
                }
            }
            return label
        }
    }
}
