import MCP

/// Conversions between the app's ``JSONValue`` and the Swift MCP SDK's `Value`. The app keeps
/// `JSONValue` at its edges (#2548), so the MCP clients convert at the SDK boundary instead of
/// every caller moving to `Value`. The two enums have the same seven cases, so both directions
/// are lossless.
extension JSONValue {
    /// Converts an SDK `Value` to a `JSONValue`.
    public init(_ value: MCP.Value) {
        switch value {
        case .null: self = .null
        case .bool(let b): self = .bool(b)
        case .int(let i): self = .int(i)
        case .double(let d): self = .double(d)
        case .string(let s): self = .string(s)
        case .array(let a): self = .array(a.map(JSONValue.init))
        case .object(let o): self = .object(o.mapValues(JSONValue.init))
        }
    }

    /// This value as an SDK `Value`.
    public var mcpValue: MCP.Value {
        switch self {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .int(let i): return .int(i)
        case .double(let d): return .double(d)
        case .string(let s): return .string(s)
        case .array(let a): return .array(a.map(\.mcpValue))
        case .object(let o): return .object(o.mapValues(\.mcpValue))
        }
    }
}
