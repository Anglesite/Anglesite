import Testing
import Foundation
@testable import AnglesiteAppCore

/// Flashing light can cause seizures, so these numbers are a safety limit and not a matter of taste.
/// https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html
@Suite("Neon flicker")
struct NeonFlickerTests {
    /// When the light changes by a tenth or more. Two of these, up and down, make one flash.
    private static func changes(in flicker: NeonFlicker, from start: TimeInterval) -> [TimeInterval] {
        [flicker.sign, flicker.lastStroke].flatMap { keys in
            zip(keys, keys.dropFirst())
                .filter { abs($0.light - $1.light) >= 0.1 }
                .map { start + $0.0.time }
        }
    }

    @Test("No second holds more than three flashes")
    func flashesPerSecond() {
        let strike = NeonFlicker.strike, hum = NeonFlicker.hum
        let changes = Self.changes(in: strike, from: 0)
            + Self.changes(in: hum, from: strike.duration)
            + Self.changes(in: hum, from: strike.duration + hum.duration)
        #expect(!changes.isEmpty)
        for start in changes {
            #expect(changes.filter { (start...(start + 1)).contains($0) }.count <= 6)
        }
    }

    @Test("The light is full where one part hands over to the next")
    func seams() {
        for keys in [NeonFlicker.hum.sign, NeonFlicker.hum.lastStroke] {
            #expect(keys.first == NeonFlicker.Key(0, 1))
            #expect(keys.last == NeonFlicker.Key(NeonFlicker.hum.duration, 1))
        }
        #expect(NeonFlicker.strike.sign.last?.light == 1)
        #expect(NeonFlicker.strike.lastStroke.last?.light == 1)
    }

    @Test("The times only go forward, and both tracks have the same length")
    func times() {
        for flicker in [NeonFlicker.strike, .hum] {
            #expect(flicker.lastStroke.last?.time == flicker.duration)
            for keys in [flicker.sign, flicker.lastStroke] {
                #expect(zip(keys, keys.dropFirst()).allSatisfy { $0.time < $1.time })
            }
        }
    }
}
