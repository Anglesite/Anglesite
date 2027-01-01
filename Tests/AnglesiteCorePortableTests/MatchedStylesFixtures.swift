import Foundation
@testable import AnglesiteCore

extension CSSPropertyCatalog {
    /// The file that ships in the app.
    static func template() throws -> CSSPropertyCatalog {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/CSSProperties/properties.json")
        return try CSSPropertyCatalog(data: Data(contentsOf: file))
    }
}

/// Builds the message body of `anglesite:matched-styles`, as JavaScript gives it.
func matchedStylesBody(rules: [[String: Any]], elements: [[String: Any]]) -> [String: Any] {
    [
        "type": "anglesite:matched-styles",
        "rules": rules.map {
            let more = ["atRules": [], "file": NSNull(), "index": 0, "of": 1, "layer": NSNull(), "layerName": NSNull()] as [String: Any]
            return $0.merging(more) { given, _ in given }
        },
        "elements": elements.map {
            let more = [
                "tag": "p", "id": NSNull(), "classes": [], "file": NSNull(), "line": NSNull(), "column": NSNull(), "inline": [],
            ] as [String: Any]
            return $0.merging(more) { given, _ in given }
        },
    ]
}

func reportedRule(_ selector: String, _ declarations: [String: String], _ more: [String: Any] = [:]) -> [String: Any] {
    let list: [[String: Any]] = declarations.sorted { $0.key < $1.key }.map { property, value in
        value.hasSuffix("!important")
            ? ["property": property, "value": String(value.dropLast("!important".count)), "important": true]
            : ["property": property, "value": value]
    }
    return ["selector": selector, "declarations": list].merging(more) { _, given in given }
}

func reportedMatch(_ rule: Int, _ specificity: [Int] = [0, 1, 0], _ more: [String: Any] = [:]) -> [String: Any] {
    ["rule": rule, "specificity": specificity].merging(more) { _, given in given }
}
