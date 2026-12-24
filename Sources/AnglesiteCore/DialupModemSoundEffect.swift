import Foundation

/// The sound of a K56flex modem call, computed from the signals that make it.
///
/// Each part is the signal that the standards define, at its real frequency, bit rate, level and
/// duration, in the order of a real call: dial tone, DTMF, ringing, the V.8 bis and V.8 exchanges,
/// V.34 line probing, 56K training, and data. The two modems have a track each and answer each
/// other over a line with a delay, so they overlap as they do on a real line. Then the result
/// goes through the line and the small speaker of the calling modem.
///
/// K56flex was never published. The parts that are not documented are stand-ins, and each one is
/// marked in the code. The sources are in
/// `docs/superpowers/specs/2026-07-28-dialup-modem-sound-effect-design.md`.
///
/// Pure `Foundation` math only (no `AVFoundation`) so this keeps compiling and testing on the
/// Linux CI lane along with the rest of `AnglesiteCore`.
public enum DialupModemSoundEffect {
    /// The sample rate of ``DialupModemSoundEffect/samples()``: 8000 Hz, the rate of the telephone network (ITU-T G.711).
    /// There is nothing above 4 kHz on a telephone line, so a higher rate would add no detail.
    /// `DialupSoundEffectPlayer` gives this rate to the audio engine, which converts it for the
    /// output device.
    public static let sampleRate: Double = DialupModemSignals.sampleRate

    /// The number the handshake "dials": 802-748-1210, The Kingdom Connection BBS.
    public static let dialedDigits = "8027481210"

    /// The whole call, from off-hook to the moment the modem turns its speaker off, as samples
    /// within `[-1, 1]`. Pure function: each call returns identical output.
    ///
    /// The call is made to be played one time and not in a loop. A modem at its usual setting
    /// (`ATM1`) is silent after it connects.
    public static func samples() -> [Float] { placeCall().heard() }

    // MARK: - The call

    /// The parts of the call, in order of their start. Tests use them to find each signal.
    enum Part: String, CaseIterable {
        case dialTone, dialing, ringing
        case capabilitiesRequest, capabilitiesReply, capabilitiesList, modeSelect, acknowledgement
        case answerTone, callMenu, jointMenu
        case answererProbe, callerProbe, probeResults
        case serverTraining, serverPattern, callerTraining, serverRetraining, data
    }

    /// The time for a signal to cross the line in one direction.
    private static let delay = 0.010

    /// The time a modem takes to recognize a signal before it reacts.
    private static let detection = 0.040

    /// The transmit level of both modems, in dBm0.
    private static let nominal = -10.0

    static func placeCall() -> Call {
        var call = Call()
        dial(&call)
        exchangeCapabilities(&call)
        agreeOnModulation(&call)
        probeLine(&call)
        train(&call)
        return call
    }

    // MARK: Dialing

    /// DTMF low/high frequency pairs per digit (ITU-T Q.23).
    static let dtmfFrequencies: [Character: (low: Double, high: Double)] = [
        "1": (697, 1209), "2": (697, 1336), "3": (697, 1477),
        "4": (770, 1209), "5": (770, 1336), "6": (770, 1477),
        "7": (852, 1209), "8": (852, 1336), "9": (852, 1477),
        "0": (941, 1336),
    ]

    /// The duration of a DTMF digit and of the gap after it: the usual value of register S11.
    static let digitDuration = 0.095

    private static func dial(_ call: inout Call) {
        call.click(at: 0.05)
        call.wait(until: 0.25)
        // The first digit stops the dial tone.
        call.network(
            DialupModemSignals.dualTone(350, 440, seconds: 0.9, level: -13), as: .dialTone)
        let start = call.now
        for digit in dialedDigits {
            guard let pair = dtmfFrequencies[digit] else { continue }
            // The high tone is sent 2 dB stronger, because the line weakens it more.
            let tone = DialupModemSignals.tones(
                [(pair.low, 0), (pair.high, 2)], seconds: digitDuration, level: -9)
            call.caller(tone)
            call.wait(digitDuration)
        }
        call.mark(.dialing, from: start)
        // The network finds the other end.
        call.wait(0.7)
        // Ringing is 2 s on and 4 s off in North America. This server answers in the first ring.
        call.network(
            DialupModemSignals.dualTone(440, 480, seconds: 1.1, level: -19), as: .ringing)
        call.click(at: call.now)
        // V.8 bis: the answering station is silent for at least 400 ms.
        call.wait(0.5)
    }

    // MARK: V.8 bis

    /// V.8 bis transaction 12, with which the modems find out that both of them know K56flex.
    private static func exchangeCapabilities(_ call: inout Call) {
        typealias Signals = DialupModemSignals
        let turnaround = delay + detection
        // CRe is sent 12 dB low, because a person may have picked up the telephone.
        call.answerer(
            Signals.dualTone(1375, 2002, seconds: 0.4, level: nominal - 12)
                + Signals.tones([(400, 0)], seconds: 0.1, level: nominal - 12),
            as: .capabilitiesRequest)
        call.wait(turnaround)
        call.caller(
            Signals.dualTone(1529, 2225, seconds: 0.4, level: nominal)
                + Signals.tones([(1900, 0)], seconds: 0.1, level: nominal),
            as: .capabilitiesReply)
        call.wait(turnaround)
        call.answerer(
            Signals.v21(capabilitiesMessage(type: 0x12), channel: .low, level: nominal),
            as: .capabilitiesList)
        call.wait(turnaround)
        call.caller(
            Signals.v21(capabilitiesMessage(type: 0x11), channel: .high, level: nominal),
            as: .modeSelect)
        call.wait(turnaround)
        call.answerer(
            Signals.v21(frame([0x14]), channel: .low, level: nominal), as: .acknowledgement)
        call.wait(0.075)
    }

    /// The information field of a capabilities list (CL) or mode select (MS) message.
    private static func capabilitiesMessage(type: UInt8) -> [Bool] {
        frame([
            type,
            0xC9,  // V.8 follows, ACK(1) wanted, non-standard field present
            0x80, 0x80,
            0x81, 0xC6,  // data, with V.42 and V.42 bis
            // Stand-in: K56flex is in the non-standard field, and its bytes were not published.
            // The country code (USA) is real; the bytes after it are zeros.
            0x06, 0xB5, 0x02, 0x00, 0x00, 0x00, 0x00,
        ])
    }

    /// Puts `octets` in a V.8 bis message: 100 ms of mark, flags, the octets with a zero after
    /// every five ones, and the check sum.
    private static func frame(_ octets: [UInt8]) -> [Bool] {
        let flag = bits("01111110")
        let body = octets.flatMap(octetBits)
        var stuffed: [Bool] = [], ones = 0
        for bit in body + DialupModemSignals.checksum(body).map({ !$0 }) {
            stuffed.append(bit)
            ones = bit ? ones + 1 : 0
            if ones == 5 {
                stuffed.append(false)
                ones = 0
            }
        }
        return repeated([true], 30) + repeated(flag, 3) + stuffed + repeated(flag, 2)
    }

    // MARK: V.8

    /// The V.8 menu: ten ones, a sync pattern, then octets with a start and a stop bit. They say:
    /// data call; V.34; V.32 bis and V.22 bis; V.21; V.42 error correction.
    static let menu: [Bool] = bits("1111111111" + "0000001111")
        + [0xC1, 0x45, 0x13, 0x90, 0x2A].flatMap { [false] + octetBits($0) + [true] }

    private static func agreeOnModulation(_ call: inout Call) {
        typealias Signals = DialupModemSignals
        let menuDuration = Double(menu.count) / 300
        let start = call.now
        // The caller waits 1 s, so that the answer tone can switch off the echo cancellers.
        let callMenuStart = start + delay + detection + 1
        // The answerer reads the menu two times before it replies.
        let jointMenuStart = callMenuStart + 2 * menuDuration + delay + detection
        let answerTone = Signals.answerTone(seconds: jointMenuStart - start, level: nominal)
        // The caller reads the reply two times, ends its octet and sends CJ (three zero octets).
        let replyRead = jointMenuStart + 2 * menuDuration + delay
        let callMenuBits = Int(((replyRead - callMenuStart) * 30).rounded(.up)) * 10
        let terminator = repeated(repeated([false], 9) + [true], 3)
        let callMenu = Array(repeated(menu, 8).prefix(callMenuBits)) + terminator
        let end = callMenuStart + Double(callMenu.count) / 300
        let jointMenu = Array(repeated(menu, 8).prefix(Int((end + delay - jointMenuStart) * 300)))

        call.answerer(answerTone, as: .answerTone)
        call.wait(until: callMenuStart)
        call.caller(Signals.v21(callMenu, channel: .low, level: nominal), as: .callMenu)
        call.wait(until: jointMenuStart)
        call.answerer(Signals.v21(jointMenu, channel: .high, level: nominal), as: .jointMenu)
        call.wait(0.075)
    }

    // MARK: V.34 phase 2

    /// Probing and ranging. Each modem sends its data (INFO0) and then a steady tone: Tone A
    /// (2400 Hz) from the answerer and Tone B (1200 Hz) from the caller. They reverse the phase of
    /// the tones to measure the delay of the line, and send L1 and L2 to measure its response.
    private static func probeLine(_ call: inout Call) {
        // All of phase 2 fits a grid of 600 per second. These are the times on it.
        let step = 1.0 / 600
        let trip = Int((delay / step).rounded())
        let reply = 24  // 40 ms from a reversal that arrives to the reversal that answers it
        let tail = 6  // 10 ms of tone after a reversal
        let listening = 240  // how long a modem listens to L2: up to 500 ms, here 400 ms
        let probe = 96 + listening + 2 * trip + 18  // L1, then L2 until the other tone is heard

        let start = call.now
        func at(_ position: Int) -> Double { start + Double(position) * step }

        // The answerer: INFO0a, Tone A, two reversals, L1 and L2.
        let info0Length = 49
        let firstReversal = info0Length + 36
        let callerReversal = firstReversal + trip + reply
        let secondReversal = callerReversal + trip + reply
        let answererProbe = secondReversal + tail
        // The caller hears L1 and L2, sends Tone B, and the answerer replies with Tone A.
        let toneB = answererProbe + trip + 96 + listening
        let toneA = answererProbe + probe
        let thirdReversal = toneA + 30
        let lastReversal = thirdReversal + trip + reply
        let callerProbe = lastReversal + tail
        let finalToneA = callerProbe + trip + 96 + listening
        // The caller hears Tone A and sends its results. The answerer replies with its own.
        let info1c = callerProbe + probe
        let info1cLength = 109, info1aLength = 70
        let info1a = info1c + info1cLength + trip + 6

        call.wait(until: at(0))
        call.answerer(answererTone(
            info: info(length: info0Length, payload: 0x3A5D),
            tone: toneBits(
                from: info0Length, to: answererProbe, reversals: [firstReversal, secondReversal])))
        call.wait(until: at(0))
        call.caller(callerTone(info(length: info0Length, payload: 0x3A5F)
            + toneBits(from: info0Length, to: callerReversal + tail, reversals: [callerReversal])))

        call.wait(until: at(answererProbe))
        call.answerer(lineProbe(steps: probe), as: .answererProbe)
        call.wait(until: at(toneB))
        call.caller(callerTone(toneBits(from: toneB, to: lastReversal + tail, reversals: [lastReversal])))
        call.wait(until: at(toneA))
        call.answerer(answererTone(
            tone: toneBits(from: toneA, to: thirdReversal + tail, reversals: [thirdReversal])))

        call.wait(until: at(callerProbe))
        call.caller(lineProbe(steps: probe), as: .callerProbe)
        call.wait(until: at(finalToneA))
        call.answerer(answererTone(
            info: info(length: info1aLength, payload: 0x2C_719E),
            tone: repeated([false], info1a - finalToneA), infoFirst: false))
        call.wait(until: at(info1c))
        call.caller(callerTone(info(length: info1cLength, payload: 0x51B3_64D2)), as: .probeResults)
        call.wait(until: at(info1a + info1aLength))
    }

    /// L1 for 160 ms at 6 dB above the nominal level, then L2 at the nominal level.
    private static func lineProbe(steps: Int) -> [Double] {
        let seconds = Double(steps) / 600
        return DialupModemSignals.ramped(
            DialupModemSignals.lineProbe(seconds: 0.16, level: nominal + 6)
                + DialupModemSignals.lineProbe(seconds: seconds - 0.16, level: nominal))
    }

    /// The answerer's carrier in phase 2: 2400 Hz, with a guard tone at 1800 Hz. The guard tone is
    /// 7 dB down below an INFO sequence and at the nominal level below Tone A.
    private static func answererTone(
        info: [Bool] = [], tone: [Bool] = [], infoFirst: Bool = true
    ) -> [Double] {
        let bits = infoFirst ? info + tone : tone + info
        let carrier = DialupModemSignals.dpsk600(bits, carrier: 2400, level: nominal - 1)
        let quiet = DialupModemSignals.amplitude(nominal - 7)
        let loud = DialupModemSignals.amplitude(nominal)
        let samples = carrier.enumerated().map { index, sample -> Double in
            let time = Double(index) / sampleRate
            let bit = Int(time * 600)
            let isInfo = infoFirst ? bit < info.count : bit >= tone.count
            return sample + (isInfo ? quiet : loud) * sin(2 * .pi * 1800 * time)
        }
        return DialupModemSignals.ramped(samples)
    }

    /// The caller's carrier in phase 2: 1200 Hz.
    private static func callerTone(_ bits: [Bool]) -> [Double] {
        DialupModemSignals.ramped(DialupModemSignals.dpsk600(bits, carrier: 1200, level: nominal))
    }

    private static func toneBits(from start: Int, to end: Int, reversals: Set<Int>) -> [Bool] {
        (start..<end).map { reversals.contains($0) }
    }

    /// An INFO sequence: fill, frame sync, the fields, the check sum and fill. The fields hold
    /// plausible values, because no modem reads them.
    private static func info(length: Int, payload: UInt64) -> [Bool] {
        let fields = (0..<(length - 32)).map { payload >> UInt64($0 % 40) & 1 == 1 }
        return bits("1111" + "01110010") + fields + DialupModemSignals.checksum(fields) + bits("1111")
    }

    // MARK: 56K training

    /// The server's training signals, one symbol per sample. The order and the lengths of the long
    /// parts come from libv90modem, which rebuilt K56flex and compared it with real servers.
    private static func train(_ call: inout Call) {
        typealias Signals = DialupModemSignals
        let patternLead = 536  // 67 ms: a real client spoke this long after Js began
        let patternHold = 2_400  // 300 ms after the client's S

        // Phase 3. The server is alone on the line.
        call.wait(0.070)
        var server = ServerSignal(level: nominal - 2)
        server.reversal()
        // Stand-in: the lengths of TRN1A and TRN1B are not documented. V.90 trains for 2040.
        server.training(2_040)
        server.training(2_040, shaped: true)
        server.training(16_416)
        call.answerer(server.take(), as: .serverTraining)

        // Js, a short pattern that repeats, until the caller answers.
        let callerStart = call.now + Double(patternLead) / sampleRate
        server.pattern(patternLead + patternHold + 2 * Signals.sampleCount(delay))
        call.answerer(server.take(), as: .serverPattern)

        // The caller trains while the server is silent, and does not stop when the server returns.
        let silence = 12_304.0 / sampleRate
        let retraining = call.now + silence
        let retrainingSymbols = 8_320 + 4_080
        let parameters = 704 + 264 * 6
        let callerEnd = retraining + Double(retrainingSymbols + parameters - 960) / sampleRate
        let dataDuration = 0.45
        call.wait(until: callerStart)
        var client = CallerSignal(level: nominal)
        client.synchronize()
        client.equalizerTraining()
        client.scrambled(seconds: callerEnd - callerStart - client.seconds)
        client.data(seconds: dataDuration)
        call.caller(client.take(), as: .callerTraining)

        call.wait(until: retraining)
        server.reversal()
        server.training(8_320)
        server.training(4_080, shaped: true)
        // MP: the server's parameters, until 120 ms after the end of the caller's.
        server.training(parameters)
        call.answerer(server.take(), as: .serverRetraining)
        server.data(Signals.sampleCount(dataDuration - 0.12))
        call.answerer(server.take(), as: .data)
    }

    /// The 56K signal from the server: µ-law codewords that go directly on the digital network,
    /// 8000 per second, so its hiss is flat up to the edge of the telephone band.
    private struct ServerSignal {
        private let amplitude: Double
        private var scrambler = DialupModemSignals.Scrambler(.answerer)
        private var samples: [Double] = []

        init(level: Double) { amplitude = DialupModemSignals.rms(level) }

        mutating func take() -> [Double] {
            defer { samples = [] }
            return samples
        }

        /// R: three symbols up and three down, a short 1333 Hz tone, and then its inverse.
        /// Stand-in: this pattern and its length are from V.90.
        mutating func reversal() {
            for index in 0..<432 {
                let sign = (index / 3).isMultiple(of: 2) == (index < 384)
                samples.append(sign ? amplitude : -amplitude)
            }
        }

        /// TRN: one level, with a sign from the scrambler.
        ///
        /// Stand-in: a listener says that K56flex sounds "as if someone's cutting in and out a few
        /// different high-pass filters". `shaped` makes that change with the spectral shaping idea
        /// of V.90, but which parts of the signal real servers shaped is not documented.
        mutating func training(_ count: Int, shaped: Bool = false) {
            var previous = 0.0
            for _ in 0..<count {
                let symbol = scrambler.ones(1) == 1 ? amplitude : -amplitude
                samples.append(shaped ? 0.8 * (symbol - 0.75 * previous) : symbol)
                previous = symbol
            }
        }

        /// Js: a word of 32 symbols that repeats, so it is a buzz with a line every 250 Hz.
        /// Stand-in: the word itself is not documented.
        mutating func pattern(_ count: Int) {
            let word: UInt32 = 0b0001_1010_1100_1111_0010_0110_1011_1000
            for index in 0..<count {
                samples.append(word >> UInt32(index % 32) & 1 == 1 ? amplitude : -amplitude)
            }
        }

        /// Data: many levels.
        mutating func data(_ count: Int) {
            for _ in 0..<count {
                let sign = scrambler.ones(1) == 1 ? 1.0 : -1.0
                samples.append(sign * amplitude * Double(scrambler.ones(5)) / 18)
            }
        }
    }

    /// The caller's V.34 signal: 3200 symbols per second on a carrier of 1829 Hz.
    private struct CallerSignal {
        private typealias Symbol = DialupModemSignals.Symbol
        private let level: Double
        private let symbolRate = 3_200.0
        private var scrambler = DialupModemSignals.Scrambler(.caller)
        private var symbols: [Symbol] = []

        init(level: Double) { self.level = level }

        var seconds: Double { Double(symbols.count) / symbolRate }

        /// S and its inverse: two points that alternate, which is a chord of the carrier and the
        /// two edges of the band.
        mutating func synchronize() {
            for index in 0..<144 {
                let turn = index.isMultiple(of: 2) ? 0.0 : 90
                symbols.append(Symbol(degrees: turn + (index < 128 ? 0 : 180)))
            }
        }

        /// PP: a sequence of 48 symbols, six times.
        mutating func equalizerTraining() {
            for index in 0..<288 {
                let (k, i) = (index / 4, index % 4)
                symbols.append(Symbol(degrees: 30 * Double(k * i + (k % 3 == 1 ? 4 : 0))))
            }
        }

        /// TRN, J and MP. All of them go through the scrambler on four points, and sound the same.
        mutating func scrambled(seconds: Double) {
            for _ in 0..<Int(seconds * symbolRate) {
                symbols.append(Symbol(degrees: -90 * Double(scrambler.ones(2))))
            }
        }

        /// Data, on a square of 64 points with the same average power.
        mutating func data(seconds: Double) {
            for _ in 0..<Int(seconds * symbolRate) {
                let row = Double(2 * scrambler.ones(3) - 7), column = Double(2 * scrambler.ones(3) - 7)
                symbols.append(Symbol(row / 42.0.squareRoot(), column / 42.0.squareRoot()))
            }
        }

        func take() -> [Double] {
            DialupModemSignals.ramped(DialupModemSignals.passband(
                symbols, symbolRate: symbolRate, carrier: 12_800.0 / 7, rollOff: 0.12, level: level))
        }
    }

    // MARK: - Helpers

    private static func bits(_ text: String) -> [Bool] { text.map { $0 == "1" } }

    /// The bits of `octet`, lowest first, which is the order of transmission.
    private static func octetBits(_ octet: UInt8) -> [Bool] {
        (0..<8).map { octet >> UInt8($0) & 1 == 1 }
    }

    private static func repeated(_ bits: [Bool], _ count: Int) -> [Bool] {
        Array(repeatElement(bits, count: max(0, count)).joined())
    }

    // MARK: - The line and the speaker

    /// A call in progress: what each end sends, and when.
    struct Call {
        /// The time in the call, in seconds, at which the next signal starts.
        private(set) var now = 0.0
        /// The start and end of each part, in samples of what the caller hears.
        private(set) var parts: [Part: Range<Int>] = [:]
        private var near: [Double] = []
        private var far: [Double] = []

        mutating func wait(_ seconds: Double) { now += seconds }
        mutating func wait(until time: Double) { now = time }

        mutating func mark(_ part: Part, from start: Double, delayed: Double = 0) {
            parts[part] = DialupModemSignals.sampleCount(start + delayed)
                ..< DialupModemSignals.sampleCount(now + delayed)
        }

        /// The calling modem sends `samples` now.
        mutating func caller(_ samples: [Double], as part: Part? = nil) {
            let start = now
            Self.add(samples, to: &near, at: now)
            now += Double(samples.count) / DialupModemSignals.sampleRate
            if let part { mark(part, from: start) }
        }

        /// The answering modem sends `samples` now. The caller hears them after the line delay.
        mutating func answerer(_ samples: [Double], as part: Part? = nil) {
            let start = now
            Self.add(samples, to: &far, at: now + delay)
            now += Double(samples.count) / DialupModemSignals.sampleRate
            if let part { mark(part, from: start, delayed: delay) }
        }

        /// The caller's own telephone exchange sends `samples` now.
        mutating func network(_ samples: [Double], as part: Part) {
            let start = now
            Self.add(samples, to: &far, at: now)
            now += Double(samples.count) / DialupModemSignals.sampleRate
            mark(part, from: start)
        }

        /// The line current changes, which the speaker makes audible as a click.
        mutating func click(at time: Double) {
            let samples = (0..<80).map { 0.25 * exp(-Double($0) / 9) * cos(Double($0) * 1.1) }
            Self.add(samples, to: &near, at: time)
        }

        private static func add(_ samples: [Double], to track: inout [Double], at time: Double) {
            let start = DialupModemSignals.sampleCount(time)
            if track.count < start + samples.count {
                track += [Double](repeating: 0, count: start + samples.count - track.count)
            }
            for (index, sample) in samples.enumerated() { track[start + index] += sample }
        }

        /// What comes out of the caller's speaker.
        func heard() -> [Float] {
            typealias Biquad = DialupModemSignals.Biquad
            // The exchange cuts what comes from the network at 3.4 kHz, and at 200 Hz to stop hum.
            var exchange = [
                Biquad(.lowPass, hertz: 3_500, q: 0.52), Biquad(.lowPass, hertz: 3_500, q: 0.71),
                Biquad(.lowPass, hertz: 3_500, q: 1.93), Biquad(.highPass, hertz: 200, q: 0.71),
            ]
            // Stand-in: a speaker of 2 to 3 cm in a plastic case, with little below 400 Hz and a
            // resonance near 1.6 kHz.
            var speaker = [
                Biquad(.highPass, hertz: 330, q: 0.71), Biquad(.peak(decibels: 4), hertz: 1_600, q: 0.8),
            ]
            // The loss of the line to the exchange.
            let loss = pow(10, -4.0 / 20)
            // The hiss of the line. A fixed seed keeps the result the same each time.
            let hiss = DialupModemSignals.rms(-50) * 3.0.squareRoot()
            var seed: UInt64 = 0x1924
            func noise() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return hiss * (Double(seed >> 33) / Double(UInt64(1) << 30) - 1)
            }
            let count = max(near.count, far.count)
            // The volume of the speaker, which leaves room below full scale.
            let volume = 0.7
            return (0..<count).map { index in
                let received = index < far.count ? DialupModemSignals.muLaw(far[index]) : 0
                var sample = noise() + loss * exchange.indices.reduce(received) { exchange[$1].process($0) }
                if index < near.count { sample += near[index] }
                sample = speaker.indices.reduce(sample) { speaker[$1].process($0) }
                // The modem turns its speaker off, with a 10 ms fade to prevent a click.
                let fade = min(1, Double(count - 1 - index) / 80)
                return Float(max(-1, min(1, sample * fade * volume)))
            }
        }
    }
}
