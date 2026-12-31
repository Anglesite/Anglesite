import Foundation
import Testing
@testable import AnglesiteCore

@Suite("WYSIWYGPropDescriptor")
struct WYSIWYGPropDescriptorTests {
    @Test("round-trips through Codable for every kind")
    func codableRoundTrip() throws {
        let descriptors = [
            WYSIWYGPropDescriptor(name: "title", label: "Title", kind: .text),
            WYSIWYGPropDescriptor(name: "weight", label: "Weight", kind: .number),
            WYSIWYGPropDescriptor(name: "emphasis", label: "Emphasis", kind: .boolean),
            WYSIWYGPropDescriptor(name: "accentColor", label: "Accent Color", kind: .color),
            WYSIWYGPropDescriptor(name: "level", label: "Level", kind: .enumeration, enumOptions: ["1", "2", "3"]),
            .file(name: "src", label: "Video", fileKind: .video),
            WYSIWYGPropDescriptor(name: "height", label: "Height", kind: .number, defaultValue: "480", step: 20),
            WYSIWYGPropDescriptor(name: "src", label: "Address", kind: .embedAddress),
            WYSIWYGPropDescriptor(name: "load", label: "Load It", kind: .embedLoading, enumOptions: ["scroll", "button"]),
            WYSIWYGPropDescriptor(
                name: "letters", label: "Letter Color", kind: .themeColor, defaultValue: "background", readableOn: "wall"),
        ]
        for descriptor in descriptors {
            let data = try JSONEncoder().encode(descriptor)
            #expect(try JSONDecoder().decode(WYSIWYGPropDescriptor.self, from: data) == descriptor)
        }
    }

    @Test("enumOptions defaults to empty for non-enum kinds")
    func enumOptionsDefaultsEmpty() {
        let descriptor = WYSIWYGPropDescriptor(name: "title", label: "Title", kind: .text)
        #expect(descriptor.enumOptions.isEmpty)
    }

    @Test("decodes a descriptor written before fileKind, defaultValue, readableOn and step existed")
    func decodesWithoutLaterFields() throws {
        let json = Data(#"{"name":"title","label":"Title","kind":"text","enumOptions":[]}"#.utf8)
        let descriptor = try JSONDecoder().decode(WYSIWYGPropDescriptor.self, from: json)
        #expect(descriptor.fileKind == nil)
        #expect(descriptor.defaultValue == nil)
        #expect(descriptor.readableOn == nil)
        #expect(descriptor.step == nil)
    }
}
