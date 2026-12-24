import Testing
import Foundation
@testable import AnglesiteCore

/// Listens to the finished sound the way a modem or a spectrum analyzer would: each test measures
/// what comes out of the speaker, not the code that made it.
struct DialupModemSoundEffectTests {
    typealias Part = DialupModemSoundEffect.Part

    // One call for all tests, because each one takes a noticeable time in a debug build.
    private static let sharedCall = DialupModemSoundEffect.placeCall()
    private static let sharedSamples = sharedCall.heard()

    private var call: DialupModemSoundEffect.Call { Self.sharedCall }
    private var samples: [Float] { Self.sharedSamples }

    // MARK: - The whole call

    @Test("The call is about as long as a fast real one")
    func duration() {
        let seconds = Double(samples.count) / DialupModemSoundEffect.sampleRate
        #expect(seconds > 17 && seconds < 22)
    }

    @Test("Every sample stays below full scale, so nothing clips")
    func samplesInRange() {
        let peak = samples.map(abs).max() ?? 0
        #expect(peak > 0.2 && peak < 0.9)
    }

    @Test("Generation is deterministic")
    func deterministic() {
        #expect(DialupModemSoundEffect.samples() == samples)
    }

    @Test("The sound starts and ends without a click")
    func quietEnds() throws {
        #expect(abs(try #require(samples.first)) < 0.01)
        #expect(abs(try #require(samples.last)) < 0.01)
    }

    @Test("The parts come in the order of a real call")
    func order() throws {
        let starts = try Part.allCases.map { try #require(call.parts[$0]).lowerBound }
        #expect(starts == starts.sorted())
    }

    // MARK: - Dialing and ringing

    @Test("The dial tone is 350 and 440 Hz, and ringing is 440 and 480 Hz")
    func networkTones() throws {
        let dialTone = try heard(.dialTone)
        #expect(level(350, in: dialTone) > 20 * level(480, in: dialTone))
        #expect(level(440, in: dialTone) > 20 * level(480, in: dialTone))
        let ringing = try heard(.ringing)
        #expect(level(440, in: ringing) > 20 * level(350, in: ringing))
        #expect(level(480, in: ringing) > 20 * level(350, in: ringing))
    }

    @Test("A DTMF decoder reads the Kingdom Connection's number")
    func dialsExpectedNumber() throws {
        let dialing = Array(try heard(.dialing))
        let slot = Int(2 * DialupModemSoundEffect.digitDuration * DialupModemSoundEffect.sampleRate)
        let decoded = stride(from: 0, to: dialing.count, by: slot).map { start -> Character in
            let tone = dialing[start..<(start + slot / 2)]
            func strongest(_ frequencies: [Double]) -> Double {
                frequencies.max { level($0, in: tone) < level($1, in: tone) } ?? 0
            }
            let low = strongest([697, 770, 852, 941]), high = strongest([1209, 1336, 1477])
            return DialupModemSoundEffect.dtmfFrequencies.first { $0.value == (low, high) }?.key ?? "?"
        }
        #expect(String(decoded) == "8027481210")
        #expect(DialupModemSoundEffect.dialedDigits == "8027481210")
    }

    // MARK: - V.8 bis and V.8

    @Test("The V.8 bis requests are the two dual tones, each with its own last tone")
    func capabilitiesTones() throws {
        for (part, pair, last) in [
            (Part.capabilitiesRequest, [1375.0, 2002], 400.0),
            (.capabilitiesReply, [1529, 2225], 1900),
        ] {
            let signal = try heard(part)
            let first = signal.prefix(3_200), second = signal.suffix(700)
            for hertz in pair { #expect(level(hertz, in: first) > 20 * level(last, in: first)) }
            #expect(level(last, in: second) > 5 * level(pair[0], in: second))
        }
    }

    @Test("The answer tone reverses its phase every 450 ms and does not fade when it does")
    func answerTone() throws {
        let tone = Array(try heard(.answerTone).prefix(8_000))
        // The phase of 2100 Hz in windows of 20 ms.
        let windows = stride(from: 0, to: tone.count - 160, by: 160).map { start in
            component(2100, in: tone[start..<(start + 160)], from: start)
        }
        let reversals = zip(windows, windows.dropFirst()).enumerated().filter { _, pair in
            pair.0.real * pair.1.real + pair.0.imaginary * pair.1.imaginary < 0
        }.map(\.offset)
        // 450 ms and 900 ms are windows 22 and 45.
        #expect(reversals.count == 2)
        #expect(zip(reversals, [22, 45]).allSatisfy { abs($0 - $1) <= 1 })
        // The envelope goes from 0.8 to 1.2 of the average, also around a reversal.
        let levels = stride(from: 160, to: tone.count - 40, by: 40).map { start in
            tone[start..<(start + 40)].reduce(0) { $0 + $1 * $1 }
        }
        #expect((levels.min() ?? 0) > 0.3 * (levels.max() ?? 1))
    }

    @Test("A V.21 receiver reads the V.8 menu from the caller")
    func callMenu() throws {
        let signal = Array(try heard(.callMenu))
        let menu = DialupModemSoundEffect.menu
        let received = menu.indices.map { bit -> Bool in
            let start = Int(Double(bit) * 8_000 / 300)
            let window = signal[start..<(start + 26)]
            return level(980, in: window, from: start) > level(1180, in: window, from: start)
        }
        #expect(received == menu)
    }

    @Test("Both modems send at the same time")
    func overlap() throws {
        let caller = try #require(call.parts[.callMenu]), answerer = try #require(call.parts[.jointMenu])
        #expect(caller.overlaps(answerer))
        // Their V.21 channels are far apart, so each one is easy to hear below the other.
        let together = Array(samples[caller.clamped(to: answerer)])
        let quiet = averagePower(3_000, in: together)
        #expect(averagePower(1_100, in: together) > 100 * quiet)
        #expect(averagePower(1_750, in: together) > 100 * quiet)
    }

    // MARK: - V.34 and 56K

    @Test("Line probing is a comb of 150 Hz with four gaps", arguments: [Part.answererProbe, .callerProbe])
    func lineProbe(part: Part) throws {
        let probe = try heard(part).dropFirst(1_600).prefix(1_600)
        let present = [600.0, 1050, 1500, 2100, 2700, 3000].map { level($0, in: probe) }
        let absent = [900.0, 1800].map { level($0, in: probe) }
        #expect((present.min() ?? 0) > 5 * (absent.max() ?? 1))
    }

    @Test("Training is a hiss and not a chord", arguments: [Part.serverTraining, .callerTraining])
    func trainingIsNoise(part: Part) throws {
        // The middle second of the part.
        let signal = Array(try heard(part))
        let middle = Array(signal[(signal.count / 2 - 4_000)..<(signal.count / 2 + 4_000)])
        // The average power in bands of 100 Hz. A chord leaves most of them empty.
        let bands = stride(from: 700.0, through: 2_900, by: 100).map { averagePower($0, in: middle) }
        #expect((bands.min() ?? 0) > 0.1 * (bands.max() ?? 1))
    }

    @Test("The repeated 56K pattern is a buzz with lines every 250 Hz")
    func serverPattern() throws {
        // Before the caller starts to train.
        let pattern = try heard(.serverPattern).dropFirst(40).prefix(480)
        let onLines = [750.0, 1250, 1750, 2250].map { level($0, in: pattern) }.reduce(0, +)
        // Each frequency has a whole number of cycles in the 480 samples.
        let between = [800.0, 1300, 1800, 2300].map { level($0, in: pattern) }.reduce(0, +)
        #expect(onLines > 5 * between)
    }

    @Test("The line carries nothing above the telephone band")
    func telephoneBand() throws {
        let hiss = try heard(.serverTraining).suffix(8_000)
        #expect(level(3_900, in: hiss) < 0.1 * level(3_000, in: hiss) + 0.001)
    }

    // MARK: - Measurement

    private func heard(_ part: Part) throws -> ArraySlice<Float> {
        samples[try #require(call.parts[part])]
    }

    /// The amplitude of the sine wave of `hertz` in `signal`.
    private func level(_ hertz: Double, in signal: ArraySlice<Float>, from start: Int = 0) -> Double {
        let (real, imaginary) = component(hertz, in: signal, from: start)
        return (real * real + imaginary * imaginary).squareRoot()
    }

    /// The average power in a band of about 100 Hz around `hertz`, from windows of 10 ms.
    private func averagePower(_ hertz: Double, in signal: [Float]) -> Double {
        let starts = stride(from: 0, through: signal.count - 80, by: 80)
        let total = starts.reduce(0.0) { sum, start in
            let magnitude = level(hertz, in: signal[start..<(start + 80)])
            return sum + magnitude * magnitude
        }
        return total / Double(max(1, signal.count / 80))
    }

    /// One term of a Fourier transform. `start` is the time of the first sample, which keeps the
    /// phase comparable between windows.
    private func component(
        _ hertz: Double, in signal: ArraySlice<Float>, from start: Int
    ) -> (real: Double, imaginary: Double) {
        var real = 0.0, imaginary = 0.0
        for (index, sample) in signal.enumerated() {
            let angle = 2 * Double.pi * hertz * Double(start + index) / DialupModemSoundEffect.sampleRate
            real += Double(sample) * cos(angle)
            imaginary += Double(sample) * sin(angle)
        }
        let scale = 2 / Double(max(1, signal.count))
        return (real * scale, imaginary * scale)
    }
}
