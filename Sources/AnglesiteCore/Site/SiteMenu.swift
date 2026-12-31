import Foundation

/// The navigation menu of a site (#2945): links, and folders with links, one level deep.
///
/// This is the menu as the editor changes it. ``SiteMenuStore`` reads and writes the file.
public struct SiteMenu: Sendable, Equatable {
    /// A link, or a folder with links.
    public struct Item: Sendable, Equatable, Identifiable {
        /// Only for the editor. The file doesn't have it.
        public let id: UUID
        /// The words that a visitor sees.
        public var label: String
        /// What a link opens. A folder has none.
        public var path: String
        /// The links of a folder, or `nil` for a link. A folder has no folder in it.
        public var links: [Item]?

        /// A link.
        public init(label: String, path: String, id: UUID = UUID()) {
            self.id = id
            self.label = label
            self.path = path
        }

        /// A folder.
        public init(label: String, links: [Item], id: UUID = UUID()) {
            self.id = id
            self.label = label
            path = ""
            self.links = links
        }

        /// Whether this is a folder.
        public var isFolder: Bool { links != nil }
    }

    /// One line of the editor: an item, and the folder that it is in.
    public struct Row: Sendable, Equatable, Identifiable {
        /// The item's own identity.
        public var id: UUID { item.id }
        /// The link or the folder.
        public let item: Item
        /// The folder that the link is in, or `nil` at the top.
        public let folder: UUID?
    }

    /// The menu, in its order.
    public var items: [Item]

    /// A menu with these items.
    public init(_ items: [Item] = []) { self.items = items }

    /// Each item, with the links of a folder right after it.
    public var rows: [Row] {
        items.flatMap { item in
            [Row(item: item, folder: nil)] + (item.links ?? []).map { Row(item: $0, folder: item.id) }
        }
    }

    /// The item with this identity, at the top or in a folder.
    public subscript(id id: UUID) -> Item? {
        get { rows.first { $0.id == id }?.item }
        set {
            guard let newValue, let place = position(of: id) else { return }
            if let folder = place.folder {
                items[folder].links?[place.index] = newValue
            } else {
                items[place.index] = newValue
            }
        }
    }

    // MARK: Changes

    /// Adds `item` after the selected one. A link goes into a selected folder, as its last link, and
    /// after a selected link in the same folder. A folder always goes at the top.
    public mutating func add(_ item: Item, after selection: UUID?) {
        guard let selection, let place = position(of: selection) else {
            items.append(item)
            return
        }
        if let folder = place.folder {
            if item.isFolder {
                items.insert(item, at: folder + 1)
            } else {
                items[folder].links?.insert(item, at: place.index + 1)
            }
        } else if items[place.index].isFolder, !item.isFolder {
            items[place.index].links?.append(item)
        } else {
            items.insert(item, at: place.index + 1)
        }
    }

    /// Removes an item, and a folder's links with it.
    ///
    /// - Returns: The item to select next, or `nil` when the menu is empty.
    @discardableResult
    public mutating func remove(_ id: UUID) -> UUID? {
        guard let place = position(of: id) else { return nil }
        if let folder = place.folder {
            items[folder].links?.remove(at: place.index)
            let links = items[folder].links ?? []
            return links.isEmpty ? items[folder].id : links[min(place.index, links.count - 1)].id
        }
        items.remove(at: place.index)
        return items.isEmpty ? nil : items[min(place.index, items.count - 1)].id
    }

    /// One step up or down.
    public enum Direction: Sendable {
        case up, down
    }

    /// Whether ``move(_:_:)`` can move the item in this direction.
    public func canMove(_ id: UUID, _ direction: Direction) -> Bool {
        var moved = self
        moved.move(id, direction)
        return moved != self
    }

    /// Moves an item one step. A link at the edge of a folder goes out of it, and a link next to a
    /// folder goes into it, so that the keyboard can reach each place that the mouse can.
    public mutating func move(_ id: UUID, _ direction: Direction) {
        guard let place = position(of: id), let item = self[id: id] else { return }
        let step = direction == .up ? -1 : 1
        let target = place.index + step
        if let folder = place.folder {
            let count = items[folder].links?.count ?? 0
            items[folder].links?.remove(at: place.index)
            if (0..<count).contains(target) {
                items[folder].links?.insert(item, at: target)
            } else {
                items.insert(item, at: direction == .up ? folder : folder + 1)
            }
            return
        }
        guard items.indices.contains(target) else { return }
        items.remove(at: place.index)
        // After the removal, the neighbor below has the item's old index.
        let neighbor = direction == .up ? target : place.index
        if items[neighbor].isFolder, !item.isFolder {
            let end = items[neighbor].links?.count ?? 0
            items[neighbor].links?.insert(item, at: direction == .up ? end : 0)
        } else {
            items.insert(item, at: target)
        }
    }

    /// Moves the item in line `source` of ``rows`` in front of line `destination`, as a drag in a list does.
    ///
    /// A link that lands under a folder's title, or between or after its links, goes into that folder. A
    /// folder lands at the top, after the folder that it was dropped in.
    public mutating func moveRow(from source: Int, to destination: Int) {
        let rows = rows
        guard rows.indices.contains(source), (0...rows.count).contains(destination),
              destination != source, destination != source + 1 else { return }
        let item = rows[source].item
        // The line above the new place, without the lines that move.
        let above = rows[..<destination].last { $0.id != item.id && $0.folder != item.id }
        remove(item.id)
        guard let above else {
            items.insert(item, at: 0)
            return
        }
        let folder = above.folder ?? (above.item.isFolder ? above.id : nil)
        if item.isFolder {
            let after = folder ?? above.id
            items.insert(item, at: (items.firstIndex { $0.id == after } ?? items.count - 1) + 1)
        } else if let folder, let index = items.firstIndex(where: { $0.id == folder }) {
            let place = items[index].links?.firstIndex(where: { $0.id == above.id }).map { $0 + 1 } ?? 0
            items[index].links?.insert(item, at: place)
        } else {
            items.insert(item, at: (items.firstIndex { $0.id == above.id } ?? items.count - 1) + 1)
        }
    }

    private func position(of id: UUID) -> (folder: Int?, index: Int)? {
        if let index = items.firstIndex(where: { $0.id == id }) { return (nil, index) }
        for (folder, item) in items.enumerated() {
            if let index = item.links?.firstIndex(where: { $0.id == id }) { return (folder, index) }
        }
        return nil
    }

    // MARK: Addresses

    /// Why a menu can't be saved.
    public enum Problem: Error, Equatable, Sendable {
        /// A link to this address, or a folder, has no words.
        case noLabel(address: String)
        /// The link with these words opens nothing.
        case noAddress(label: String)
        /// The link with these words has an address that a menu can't open.
        case badAddress(label: String)
    }

    /// The menu to save: without the spaces around words and addresses, without the lines that the owner
    /// added and left empty, and with whole addresses.
    ///
    /// - Throws: A ``Problem`` for the first item that isn't complete.
    public func completed() throws -> SiteMenu {
        SiteMenu(try items.compactMap(Self.completedItem))
    }

    private static func completedItem(_ item: Item) throws -> Item? {
        var item = item
        item.label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if let links = item.links {
            item.links = try links.compactMap(completedItem)
            if item.label.isEmpty {
                guard item.links?.isEmpty == false else { return nil }
                throw Problem.noLabel(address: "")
            }
            return item
        }
        item.path = item.path.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (item.label.isEmpty, item.path.isEmpty) {
        case (true, true): return nil
        case (true, false): throw Problem.noLabel(address: item.path)
        case (false, true): throw Problem.noAddress(label: item.label)
        case (false, false): break
        }
        guard let address = address(from: item.path) else { throw Problem.badAddress(label: item.label) }
        item.path = address
        return item
    }

    /// A whole address from what an owner types: `hours` is a page of the site, `example.com` is another
    /// site, and `hello@example.com` is an email address. `nil` for one that a menu can't open.
    static func address(from text: String) -> String? {
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        if text.hasPrefix("//") { return nil }
        if text.hasPrefix("/") || text.hasPrefix("#") { return text }
        if let scheme = text.prefixMatch(of: #/([A-Za-z][A-Za-z0-9+.\-]*):/#)?.1.lowercased() {
            // `example.com:8080` has no scheme.
            guard scheme.contains(".") else {
                return ["http", "https", "mailto", "tel"].contains(scheme) ? text : nil
            }
            return "https://" + text
        }
        if text.contains("@") { return "mailto:" + text }
        let host = text.prefix { $0 != "/" }
        return host.contains(".") ? "https://" + text : "/" + text
    }
}

extension SiteMenu.Item: Codable {
    private enum CodingKeys: String, CodingKey { case label, path, links }

    /// Reads an entry of `menu.json`.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let label = try values.decodeIfPresent(String.self, forKey: .label) ?? ""
        if let links = try values.decodeIfPresent([SiteMenu.Item].self, forKey: .links) {
            // The site shows the links of a folder in a folder in the outer one, so the editor does too.
            self.init(label: label, links: links.flatMap { $0.links ?? [$0] })
        } else {
            self.init(label: label, path: try values.decodeIfPresent(String.self, forKey: .path) ?? "")
        }
    }

    /// Writes an entry of `menu.json`, without the identity.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(label, forKey: .label)
        if let links {
            try values.encode(links, forKey: .links)
        } else {
            try values.encode(path, forKey: .path)
        }
    }
}
