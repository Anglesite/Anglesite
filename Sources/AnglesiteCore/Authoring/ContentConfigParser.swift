import Foundation

/// Turns a content config's source text into ``DeclaredCollection`` values (#2675).
///
/// Astro reads only the exported `collections` object, so that is what names a collection here:
/// `export const collections = { blog: blogCollection }` declares `blog`. A constant, or a named
/// import from a file in the site, is followed to its value.
struct ContentConfigParser {
    /// What a content config declares.
    struct Result: Equatable {
        var collections: [DeclaredCollection] = []
        /// `false` when the exported object holds something this can't follow (a spread, a computed
        /// key), so `collections` can miss one the site has.
        var isComplete = true
    }

    /// A value and the file it's in: following an import changes the file.
    private struct Value {
        let file: TypeScriptSource
        let range: Range<Int>
        /// `false` once an import was followed: only the config's own imports are.
        let canImport: Bool

        func at(_ range: Range<Int>) -> Value { Value(file: file, range: range, canImport: canImport) }
    }

    private let config: TypeScriptSource
    private let loadModule: (String) -> String?
    /// Enough for a constant that names a constant; a file whose constants name each other in a
    /// circle ends here too.
    private static let maxDepth = 8

    /// - Parameters:
    ///   - source: The content config's text.
    ///   - loadModule: Returns the source of a module the config imports from, or `nil` to leave
    ///     what it defines unread.
    init(source: String, loadModule: @escaping (String) -> String? = { _ in nil }) {
        config = TypeScriptSource(source)
        self.loadModule = loadModule
    }

    /// - Parameter only: Reads just the collection with this name, when that's all the caller needs.
    func parse(only: String? = nil) -> Result {
        let exported = config.constant("collections").map { Value(file: config, range: $0, canImport: true) }
        if let exported, let object = resolve(exported), let members = object.file.object(object.range) {
            var result = Result()
            for member in members {
                switch member {
                case .shorthand(let name) where only == nil || only == name:
                    result.collections.append(collection(name, value: constant(name, in: object)))
                case .property(let name, let range) where only == nil || only == name:
                    result.collections.append(collection(name, value: object.at(range)))
                case .shorthand, .property:
                    break
                case .spread, .unreadable:
                    result.isComplete = false
                }
            }
            return result
        }
        // No readable export: the constants are the best answer there is.
        let constants = config.constants().filter {
            (only == nil || only == $0.name) && config.calls($0.value)?.first?.name == "defineCollection"
        }
        return Result(
            collections: constants.map {
                collection($0.name, value: Value(file: config, range: $0.value, canImport: true))
            },
            isComplete: exported == nil)
    }

    // MARK: Collections

    private func collection(_ name: String, value: Value?) -> DeclaredCollection {
        let conventional = "src/content/\(name)"
        guard let value = value.flatMap({ resolve($0) }),
              let call = value.file.calls(value.range)?.first, call.name == "defineCollection",
              let arguments = call.arguments, let options = resolve(value.at(arguments)),
              let members = options.file.object(options.range)
        else { return DeclaredCollection(name: name, directory: conventional, patterns: [], schema: .unreadable) }

        var schema = DeclaredCollection.Schema.none
        var entries: (directory: String?, patterns: [String]) = (conventional, [])
        for member in members {
            switch member {
            case .property("schema", let range): schema = self.schema(options.at(range))
            case .shorthand("schema"): schema = constant("schema", in: options).map { self.schema($0) } ?? .unreadable
            case .property("loader", let range): entries = self.entries(options.at(range)) ?? entries
            case .shorthand("loader"): entries = constant("loader", in: options).flatMap { self.entries($0) } ?? entries
            case .spread: schema = .unreadable
            default: break
            }
        }
        return DeclaredCollection(
            name: name, directory: entries.directory, patterns: entries.patterns, schema: schema)
    }

    /// The folder and file patterns of Astro's `glob()` loader; no folder for `file()`, whose
    /// entries share one file. `nil` for a loader the site wrote itself or a folder worked out in
    /// code: the caller keeps the conventional folder.
    private func entries(_ value: Value) -> (directory: String?, patterns: [String])? {
        guard let value = resolve(value), let call = value.file.calls(value.range)?.first else { return nil }
        if call.name == "file" { return (nil, []) }
        guard call.name == "glob", let arguments = call.arguments, let options = resolve(value.at(arguments)),
              let members = options.file.object(options.range) else { return nil }
        var base = "."
        var patterns: [String] = []
        for case .property(let key, let range) in members {
            switch key {
            case "base":
                guard let text = string(options.at(range)) else { return nil }
                base = text
            case "pattern":
                guard let texts = strings(options.at(range)) else { return nil }
                patterns = texts
            default: break
            }
        }
        return ContentGlob.folder(base: base, patterns: patterns)
    }

    // MARK: Schemas

    private func schema(_ value: Value, depth: Int = 0) -> DeclaredCollection.Schema {
        guard depth < Self.maxDepth, let value = resolve(value) else { return .unreadable }
        let body = value.at(value.file.returned(from: value.range))
        if body.range != value.range { return schema(body, depth: depth + 1) }
        guard let calls = value.file.calls(value.range), calls.count >= 2, calls[0].name == "z",
              ["object", "strictObject", "looseObject"].contains(calls[1].name),
              let arguments = calls[1].arguments,
              var (fields, isComplete) = self.fields(value.at(arguments), depth: depth + 1)
        else { return .unreadable }
        for step in calls.dropFirst(2) {
            switch step.name {
            case "strict", "strip", "passthrough", "loose", "describe", "meta", "readonly", "brand": break
            case "extend", "safeExtend":
                guard let arguments = step.arguments,
                      let added = self.fields(value.at(arguments), depth: depth + 1) else { isComplete = false; continue }
                fields = Self.merge(fields, added.fields)
                isComplete = isComplete && added.isComplete
            case "partial" where step.arguments?.isEmpty == true:
                fields = fields.map { $0.optional() }
            // Includes `refine`: a rule across fields that a new entry could break.
            default: isComplete = false
            }
        }
        return .fields(fields, isComplete: isComplete)
    }

    private func fields(_ value: Value, depth: Int) -> (fields: [DeclaredCollection.Field], isComplete: Bool)? {
        guard depth < Self.maxDepth, let object = resolve(value),
              let members = object.file.object(object.range) else { return nil }
        var fields: [DeclaredCollection.Field] = []
        var isComplete = true
        for member in members {
            switch member {
            case .property(let key, let range):
                fields = Self.merge(fields, [field(key, object.at(range), depth: depth)])
            case .shorthand(let key):
                fields = Self.merge(fields, [field(key, constant(key, in: object), depth: depth)])
            case .spread(let range):
                if let shared = self.shared(object.at(range), depth: depth + 1) {
                    fields = Self.merge(fields, shared.fields)
                    isComplete = isComplete && shared.isComplete
                } else {
                    isComplete = false
                }
            case .unreadable: isComplete = false
            }
        }
        return (fields, isComplete)
    }

    /// What `...shared` or `...sharedSchema.shape` adds to an object.
    private func shared(_ value: Value, depth: Int) -> (fields: [DeclaredCollection.Field], isComplete: Bool)? {
        if let calls = value.file.calls(value.range), calls.count == 2, calls[1] == .init(name: "shape", arguments: nil) {
            guard let schemaValue = constant(calls[0].name, in: value),
                  case .fields(let fields, let isComplete) = schema(schemaValue, depth: depth) else { return nil }
            return (fields, isComplete)
        }
        return fields(value, depth: depth)
    }

    private static func merge(
        _ fields: [DeclaredCollection.Field], _ added: [DeclaredCollection.Field]
    ) -> [DeclaredCollection.Field] {
        added.reduce(into: fields) { merged, field in
            if let index = merged.firstIndex(where: { $0.name == field.name }) {
                merged[index] = field
            } else {
                merged.append(field)
            }
        }
    }

    // MARK: Field types

    private func field(_ name: String, _ value: Value?, depth: Int) -> DeclaredCollection.Field {
        guard let value, depth < Self.maxDepth, let resolved = resolve(value),
              let calls = resolved.file.calls(resolved.range), let first = calls.first
        else { return DeclaredCollection.Field(name: name, kind: nil, isRequired: true, starter: nil) }

        var steps = calls[...]
        if first.name == "z", first.arguments == nil { steps = steps.dropFirst() }
        if steps.first?.name == "coerce" { steps = steps.dropFirst() }
        guard let type = steps.popFirst() else {
            return DeclaredCollection.Field(name: name, kind: nil, isRequired: true, starter: nil)
        }
        var field = base(name, type, in: resolved, depth: depth)
        // A title the owner types meets "not empty"; any other rule could refuse it.
        let isTitle = ContentTypeDescriptor.titleLikeFieldNames.contains(name)
        for step in steps {
            let argument = step.arguments.map { resolved.file.text($0) } ?? ""
            switch step.name {
            case "optional", "nullish", "default", "prefault", "catch":
                field = field.optional()
                // Unset is not the same as off when the site's own default is on, or is not known.
                if field.kind == .bool, argument != "false" { field.kind = .optionalBool }
            case "nullable": field.starter = field.starter ?? "null"
            case "url": (field.kind, field.starter) = (.url, nil)
            case "array":
                field.kind = field.kind == .string ? .stringArray : nil
                field.starter = "[]"
            case "describe", "meta", "trim", "toLowerCase", "toUpperCase", "brand", "readonly", "max", "int", "finite", "safe":
                break
            case "nonempty" where isTitle, "min" where isTitle && ["0", "1"].contains(argument.prefix { $0 != "," }):
                break
            case "or", "and", "pipe", "transform": (field.kind, field.starter) = (nil, nil)
            default: field.starter = nil
            }
        }
        return field
    }

    /// The control and first value for a type before its modifiers (`.optional()`, `.min(1)`, …).
    /// A type with no control keeps `kind` nil: the entry form leaves its value as it is.
    private func base(
        _ name: String, _ type: TypeScriptSource.Call, in value: Value, depth: Int
    ) -> DeclaredCollection.Field {
        func field(_ kind: ContentTypeField.Kind?, _ starter: String?) -> DeclaredCollection.Field {
            DeclaredCollection.Field(name: name, kind: kind, isRequired: true, starter: starter)
        }
        let argument = type.arguments.map { value.at($0) }
        switch type.name {
        case "string": return field(.string, "\"\"")
        case "url": return field(.url, nil)
        case "email": return field(.string, nil)
        // An image beside the entry, or the id of another entry: text the owner can change, but
        // nothing to start a new entry with.
        case "image", "reference": return field(.string, nil)
        case "date": return field(.datetime, nil)
        case "boolean": return field(.bool, "false")
        case "number", "int": return field(.number, "0")
        case "record": return field(nil, "{}")
        case "any", "unknown": return field(nil, "\"\"")
        case "enum":
            guard let argument, let cases = strings(argument), let first = cases.first else { return field(nil, nil) }
            return field(.enum(cases: cases), "\"\(ContentScaffold.escapeYAML(first))\"")
        case "array":
            let item = argument.map { self.field(name, $0, depth: depth + 1) }
            switch item?.kind {
            case .string, .enum: return field(.stringArray, "[]")
            default: return field(nil, "[]")
            }
        case "optional", "nullish":
            return argument.map { self.field(name, $0, depth: depth + 1).optional() } ?? field(nil, nil)
        case "object", "strictObject", "looseObject":
            guard let argument, let (fields, isComplete) = self.fields(argument, depth: depth + 1),
                  isComplete, !fields.contains(where: \.isRequired) else { return field(nil, nil) }
            return field(nil, "{}")
        default: return field(nil, nil)
        }
    }

    // MARK: Following names

    /// Follows a bare name to its value; anything else is its own value.
    private func resolve(_ value: Value) -> Value? {
        var value = value
        for _ in 0..<Self.maxDepth {
            guard let name = value.file.name(value.range) else { return value }
            guard let next = constant(name, in: value) else { return nil }
            value = next
        }
        return nil
    }

    private func constant(_ name: String, in value: Value) -> Value? {
        if let range = value.file.constant(name) { return value.at(range) }
        guard value.canImport, let module = value.file.module(importing: name),
              let source = loadModule(module) else { return nil }
        let file = TypeScriptSource(source)
        return file.constant(name).map { Value(file: file, range: $0, canImport: false) }
    }

    private func string(_ value: Value) -> String? {
        resolve(value).flatMap { $0.file.string($0.range) }
    }

    /// One string or an array of them.
    private func strings(_ value: Value) -> [String]? {
        guard let value = resolve(value) else { return nil }
        guard let items = value.file.array(value.range) else { return value.file.string(value.range).map { [$0] } }
        let texts = items.compactMap { value.file.string($0) }
        return texts.count == items.count ? texts : nil
    }
}

/// The `glob()` loader's folder and patterns: which files are entries.
enum ContentGlob {
    private static let wildcards = Set("*?[]{}()!+@")

    /// The one folder every pattern starts in, relative to the site's root, and the patterns from
    /// there. The folder is `nil` when it's outside the site, or is the whole project.
    static func folder(base: String, patterns: [String]) -> (directory: String?, patterns: [String]) {
        guard !base.hasPrefix("/"), !base.contains(":") else { return (nil, []) }
        var folder: [String] = []
        for part in base.split(separator: "/") where part != "." {
            if part == ".." {
                guard folder.popLast() != nil else { return (nil, []) }
            } else {
                folder.append(String(part))
            }
        }
        var paths = patterns.map { $0.hasPrefix("./") ? String($0.dropFirst(2)) : $0 }
        // `pattern: 'projects/*.md', base: './src/content'` is the folder src/content/projects.
        while let lead = paths.first?.split(separator: "/", maxSplits: 1), lead.count == 2,
              !lead[0].contains(where: wildcards.contains), lead[0] != "..",
              paths.allSatisfy({ $0.hasPrefix(lead[0] + "/") }) {
            folder.append(String(lead[0]))
            paths = paths.map { String($0.dropFirst(lead[0].count + 1)) }
        }
        return (folder.isEmpty ? nil : folder.joined(separator: "/"), paths)
    }

    /// Whether `path` is one of the files `patterns` select. A pattern that starts with `!` takes
    /// files out. No patterns selects every file.
    static func matches(_ path: String, patterns: [String]) -> Bool {
        let included = patterns.filter { !$0.hasPrefix("!") }
        let excluded = patterns.filter { $0.hasPrefix("!") && !$0.hasPrefix("!(") }.map { String($0.dropFirst()) }
        return (included.isEmpty || included.contains { matches(path, pattern: $0) })
            && !excluded.contains { matches(path, pattern: $0) }
    }

    private static func matches(_ path: String, pattern: String) -> Bool {
        // Extended patterns (`+(a|b)`) aren't read: better to show a file too many than to hide one.
        if pattern.contains("(") { return true }
        return alternatives(pattern).contains { matches(Array(path)[...], Array($0)[...]) }
    }

    /// `*.{md,mdx}` as `*.md` and `*.mdx`.
    private static func alternatives(_ pattern: String) -> [String] {
        guard let open = pattern.firstIndex(of: "{"),
              let close = pattern[open...].firstIndex(of: "}") else { return [pattern] }
        let (head, tail) = (pattern[..<open], pattern[pattern.index(after: close)...])
        return pattern[pattern.index(after: open)..<close].split(separator: ",", omittingEmptySubsequences: false)
            .flatMap { alternatives("\(head)\($0)\(tail)") }
    }

    private static func matches(_ path: ArraySlice<Character>, _ pattern: ArraySlice<Character>) -> Bool {
        guard let first = pattern.first else { return path.isEmpty }
        let rest = pattern.dropFirst()
        if first == "*", rest.first == "*" {
            let after = rest.dropFirst()
            guard after.first == "/" else { return after.isEmpty || matchesAnywhere(path, after, acrossFolders: true) }
            // `**/` is any number of folders, none included.
            let remaining = after.dropFirst()
            if matches(path, remaining) { return true }
            return path.indices.contains { path[$0] == "/" && matches(path[($0 + 1)...], remaining) }
        }
        if first == "*" { return matchesAnywhere(path, rest, acrossFolders: false) }
        guard let next = path.first else { return false }
        if first == "[", let close = rest.dropFirst().firstIndex(of: "]") {
            var set = rest[rest.startIndex..<close]
            let isNegated = set.first == "^" || set.first == "!"
            if isNegated { set = set.dropFirst() }
            return next != "/" && contains(set, next) != isNegated && matches(path.dropFirst(), pattern[(close + 1)...])
        }
        guard next == first || (first == "?" && next != "/") else { return false }
        return matches(path.dropFirst(), rest)
    }

    private static func matchesAnywhere(
        _ path: ArraySlice<Character>, _ pattern: ArraySlice<Character>, acrossFolders: Bool
    ) -> Bool {
        var path = path
        while true {
            if matches(path, pattern) { return true }
            guard let next = path.popFirst(), acrossFolders || next != "/" else { return false }
        }
    }

    /// Whether `[a-z_]` holds `character`.
    private static func contains(_ set: ArraySlice<Character>, _ character: Character) -> Bool {
        var set = set
        while let low = set.popFirst() {
            if set.first == "-", set.count > 1 {
                let high = set[set.startIndex + 1]
                set = set.dropFirst(2)
                if low <= high, (low...high).contains(character) { return true }
            } else if low == character {
                return true
            }
        }
        return false
    }
}
