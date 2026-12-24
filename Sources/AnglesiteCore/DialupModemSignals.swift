import Foundation

/// The signal generators a dial-up call is built from: tones, the three modulations a 56K modem
/// uses on its way to data mode, and the telephone line that carries them.
///
/// Everything runs at 8000 samples per second, the rate of the telephone network itself (ITU-T
/// G.711). That is also the symbol rate of a 56K server, so its signals need no modulator: one
/// symbol is one sample.
enum DialupModemSignals {
    static let sampleRate = 8_000.0

    // MARK: - Levels

    /// The peak amplitude of a sine wave at `dBm0`, where 1.0 is the top of the G.711 µ-law range
    /// (a sine wave of +3.17 dBm0).
    static func amplitude(_ dBm0: Double) -> Double { pow(10, (dBm0 - 3.17) / 20) }

    /// The RMS value of any signal at `dBm0`.
    static func rms(_ dBm0: Double) -> Double { amplitude(dBm0) / 2.0.squareRoot() }

    static func sampleCount(_ seconds: Double) -> Int { Int((seconds * sampleRate).rounded()) }

    // MARK: - Tones

    /// Steady tones that share `level` equally, unless a tone has its own offset in dB.
    static func tones(
        _ frequencies: [(hertz: Double, offset: Double)], seconds: Double, level: Double
    ) -> [Double] {
        var result = [Double](repeating: 0, count: sampleCount(seconds))
        for tone in frequencies {
            let peak = amplitude(level + tone.offset)
            for index in result.indices {
                result[index] += peak * sin(2 * .pi * tone.hertz * Double(index) / sampleRate)
            }
        }
        return ramped(result)
    }

    /// Two equal tones with a total power of `level`.
    static func dualTone(_ first: Double, _ second: Double, seconds: Double, level: Double) -> [Double] {
        tones([(first, -3.01), (second, -3.01)], seconds: seconds, level: level)
    }

    /// ANSam, the V.8 answer tone: 2100 Hz with 15 Hz amplitude modulation between 0.8 and 1.2 of
    /// the average, and a phase reversal every 450 ms. The reversals switch off the echo
    /// cancellers in the network. They are the "snaps" in the answer tone, and the tone does not
    /// stop or fade for them.
    static func answerTone(seconds: Double, level: Double) -> [Double] {
        let peak = amplitude(level)
        let samples = (0..<sampleCount(seconds)).map { index -> Double in
            let time = Double(index) / sampleRate
            let polarity = Int(time / 0.45).isMultiple(of: 2) ? 1.0 : -1.0
            return polarity * peak * (1 + 0.2 * sin(2 * .pi * 15 * time)) * sin(2 * .pi * 2100 * time)
        }
        return ramped(samples)
    }

    /// The V.34 line-probing signal: cosines 150 Hz apart from 150 Hz to 3750 Hz. 900, 1200, 1800
    /// and 2400 Hz are left out, so that the other modem can measure noise and distortion there.
    /// L1 and L2 are this same signal at two levels.
    static func lineProbe(seconds: Double, level: Double) -> [Double] {
        /// The cosines that V.34 starts at 180 degrees.
        let inverted: Set<Int> = [300, 1650, 2250, 2700, 3000, 3150, 3300, 3450]
        let frequencies = stride(from: 150, through: 3750, by: 150)
            .filter { ![900, 1200, 1800, 2400].contains($0) }
        let period = (0..<160).map { index in
            frequencies.reduce(0.0) { sum, hertz in
                // 160 samples hold three whole periods of 150 Hz.
                let angle = 2 * Double.pi * Double(hertz) * Double(index) / sampleRate
                return sum + (inverted.contains(hertz) ? -cos(angle) : cos(angle))
            }
        }
        let peak = amplitude(level) / Double(frequencies.count).squareRoot()
        return (0..<sampleCount(seconds)).map { period[$0 % period.count] * peak }
    }

    // MARK: - Modulators

    /// V.21 frequency-shift keying at 300 bit/s: the warble of the V.8 bis and V.8 messages.
    static func v21(_ bits: [Bool], channel: V21Channel, level: Double) -> [Double] {
        let peak = amplitude(level)
        var phase = 0.0
        let samples = (0..<sampleCount(Double(bits.count) / 300)).map { index -> Double in
            let bit = bits[min(bits.count - 1, Int(Double(index) * 300 / sampleRate))]
            phase += 2 * .pi * (bit ? channel.mark : channel.space) / sampleRate
            return peak * sin(phase)
        }
        return ramped(samples)
    }

    /// The low channel is for the station that starts an exchange, the high one for the other.
    enum V21Channel {
        case low, high
        var mark: Double { self == .low ? 980 : 1650 }
        var space: Double { self == .low ? 1180 : 1850 }
    }

    /// The 600 bit/s differential phase-shift keying of V.34 phase 2. A 1 turns the carrier by 180
    /// degrees and a 0 leaves it, so a run of zeros is a steady tone (Tone A or Tone B) and one 1
    /// in it is a phase reversal.
    static func dpsk600(_ bits: [Bool], carrier: Double, level: Double) -> [Double] {
        var polarity = 1.0
        let symbols = bits.map { bit -> Symbol in
            if bit { polarity = -polarity }
            return Symbol(polarity, 0)
        }
        return passband(symbols, symbolRate: 600, carrier: carrier, rollOff: 0.75, level: level)
    }

    /// The in-phase and quadrature parts of one transmitted symbol.
    struct Symbol {
        var inPhase, quadrature: Double
        init(_ inPhase: Double, _ quadrature: Double) {
            self.inPhase = inPhase
            self.quadrature = quadrature
        }
        /// A symbol on the unit circle.
        init(degrees: Double) {
            self.init(cos(degrees * .pi / 180), sin(degrees * .pi / 180))
        }
    }

    /// Sends `symbols` on a carrier. A root-raised-cosine pulse for each symbol keeps the signal
    /// inside the telephone band.
    static func passband(
        _ symbols: [Symbol], symbolRate: Double, carrier: Double, rollOff: Double, level: Double
    ) -> [Double] {
        // Half the length of a pulse, in symbols.
        let span = 6
        let power = symbols.reduce(0) { $0 + $1.inPhase * $1.inPhase + $1.quadrature * $1.quadrature }
        guard power > 0 else { return [] }
        let gain = amplitude(level) / (power / Double(symbols.count)).squareRoot()
        return (0..<sampleCount(Double(symbols.count) / symbolRate)).map { index in
            let time = Double(index) / sampleRate
            let position = time * symbolRate - 0.5
            let nearest = Int(position.rounded())
            var inPhase = 0.0, quadrature = 0.0
            for symbol in max(0, nearest - span)...max(0, min(symbols.count - 1, nearest + span)) {
                let pulse = rootRaisedCosine(position - Double(symbol), rollOff: rollOff)
                inPhase += symbols[symbol].inPhase * pulse
                quadrature += symbols[symbol].quadrature * pulse
            }
            let angle = 2 * Double.pi * carrier * time
            return gain * (inPhase * cos(angle) - quadrature * sin(angle))
        }
    }

    /// The root-raised-cosine pulse at `offset` symbols from its centre.
    private static func rootRaisedCosine(_ offset: Double, rollOff: Double) -> Double {
        if abs(offset) < 1e-9 { return 1 - rollOff + 4 * rollOff / .pi }
        let scaled = 4 * rollOff * offset
        if abs(abs(scaled) - 1) < 1e-6 {
            let angle = Double.pi / (4 * rollOff)
            return rollOff / 2.0.squareRoot() * ((1 + 2 / .pi) * sin(angle) + (1 - 2 / .pi) * cos(angle))
        }
        let numerator = sin(.pi * offset * (1 - rollOff)) + scaled * cos(.pi * offset * (1 + rollOff))
        return numerator / (.pi * offset * (1 - scaled * scaled))
    }

    // MARK: - Bits

    /// The self-synchronizing V.34 scrambler. It makes a run of ones look random, which is why
    /// modem training sounds like a hiss and not like a tone.
    struct Scrambler {
        /// The two delays, in bits, whose outputs are added to each input bit.
        enum Generator { case caller, answerer }
        private let tap: Int
        private var register: UInt32 = 0

        init(_ generator: Generator) { tap = generator == .caller ? 18 : 5 }

        mutating func scramble(_ bit: Bool) -> Bool {
            let feedback = (register >> UInt32(tap - 1)) ^ (register >> 22)
            let output = bit != (feedback & 1 == 1)
            register = (register << 1) | (output ? 1 : 0)
            return output
        }

        /// The next `count` bits, as a number, when the input is all ones.
        mutating func ones(_ count: Int) -> Int {
            (0..<count).reduce(0) { value, position in value | (scramble(true) ? 1 << position : 0) }
        }
    }

    /// The 16-bit check sum (x^16 + x^12 + x^5 + 1, preset to ones) that V.8 bis and V.34 share,
    /// in transmission order.
    static func checksum(_ bits: [Bool]) -> [Bool] {
        var register: UInt16 = 0xFFFF
        for bit in bits {
            let feedback = (register & 1 == 1) != bit
            register >>= 1
            if feedback { register ^= 0x8408 }
        }
        return (0..<16).map { register >> UInt16($0) & 1 == 1 }
    }

    // MARK: - The line

    /// The G.711 µ-law round trip that every signal from the network goes through.
    static func muLaw(_ sample: Double) -> Double {
        let mu = 255.0
        let compressed = log(1 + mu * min(1, abs(sample))) / log(1 + mu)
        let code = (compressed * 127).rounded() / 127
        let expanded = (pow(1 + mu, code) - 1) / mu
        return sample < 0 ? -expanded : expanded
    }

    /// One second-order filter section, after the Audio EQ Cookbook.
    struct Biquad {
        private var b0, b1, b2, a1, a2: Double
        private var z1 = 0.0, z2 = 0.0

        enum Shape { case lowPass, highPass, peak(decibels: Double) }

        init(_ shape: Shape, hertz: Double, q: Double) {
            let omega = 2 * Double.pi * hertz / DialupModemSignals.sampleRate
            let alpha = sin(omega) / (2 * q), cosine = cos(omega)
            let a0: Double
            switch shape {
            case .lowPass:
                (b0, b1, b2) = ((1 - cosine) / 2, 1 - cosine, (1 - cosine) / 2)
                (a0, a1, a2) = (1 + alpha, -2 * cosine, 1 - alpha)
            case .highPass:
                (b0, b1, b2) = ((1 + cosine) / 2, -(1 + cosine), (1 + cosine) / 2)
                (a0, a1, a2) = (1 + alpha, -2 * cosine, 1 - alpha)
            case .peak(let decibels):
                let gain = pow(10, decibels / 40)
                (b0, b1, b2) = (1 + alpha * gain, -2 * cosine, 1 - alpha * gain)
                (a0, a1, a2) = (1 + alpha / gain, -2 * cosine, 1 - alpha / gain)
            }
            b0 /= a0; b1 /= a0; b2 /= a0; a1 /= a0; a2 /= a0
        }

        mutating func process(_ input: Double) -> Double {
            let output = b0 * input + z1
            z1 = b1 * input - a1 * output + z2
            z2 = b2 * input - a2 * output
            return output
        }
    }

    // MARK: - Helpers

    /// A 2 ms ramp at each end, so that a signal starts and stops without a click.
    static func ramped(_ samples: [Double]) -> [Double] {
        var result = samples
        let count = min(samples.count / 2, 16)
        for index in 0..<count {
            let gain = (Double(index) + 0.5) / Double(count)
            result[index] *= gain
            result[samples.count - 1 - index] *= gain
        }
        return result
    }
}
