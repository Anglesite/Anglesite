import Foundation

/// The level of a log line, as the [console standard](https://console.spec.whatwg.org) names it.
///
/// Each case is the name that the standard's `Printer` gets from a console function, and
/// ``severity`` is the standard's table of the four groups that a reader filters by. The standard's
/// other functions have no case here, because a log line is always text: `dir` and `dirxml` show a
/// live object or element, and `table` draws its data as text before it prints.
public enum ConsoleLevel: String, Sendable, Codable, CaseIterable {
    /// Output with no stated importance. Also what a program's line gets when it states no level.
    case log
    /// Detail that only helps to find a fault.
    case debug
    /// A call stack, with what the program says about it.
    case trace
    /// Something that happened as it should: a step done, a result.
    case info
    /// The work goes on, but without a part, or that part is tried again later.
    case warn
    /// What the person or the app asked for didn't happen.
    case error
    /// Something that the code takes as always true was false.
    case assert

    /// The four groups of levels in the standard, least severe first.
    public enum Severity: String, Sendable, CaseIterable {
        /// General output.
        case log
        /// Informative output.
        case info
        /// A warning.
        case warn
        /// An error.
        case error
    }

    /// The group that the standard puts this level in.
    public var severity: Severity {
        switch self {
        case .log, .debug, .trace: .log
        case .info: .info
        case .warn: .warn
        case .error, .assert: .error
        }
    }

    /// The pipe that Node writes this level to, so that the app's own lines use the pipes in the
    /// same way as the programs it runs.
    var stream: LogCenter.Stream {
        switch self {
        case .log, .debug, .info: .stdout
        case .trace, .warn, .error, .assert: .stderr
        }
    }
}

// MARK: Levels across a pipe

extension ConsoleLevel {
    private static let markStart = "\u{1B}]anglesite;"
    private static let markEnd = "\u{07}"

    /// `text` with a mark that carries this level through a pipe, or through a callback that passes
    /// only text. ``LogCenter`` takes the mark out again.
    ///
    /// The mark is an operating system command, which a terminal doesn't show, so a line that is read
    /// in another way still looks right.
    ///
    /// - Parameter text: One line of output.
    /// - Returns: The line with its mark.
    public func marking(_ text: String) -> String {
        Self.markStart + rawValue + Self.markEnd + text
    }

    /// Reads and removes the mark of ``marking(_:)``. It can be anywhere in the line, because the app
    /// puts the name of the guest process before the line.
    static func removingMark(from text: String) -> (level: ConsoleLevel?, text: String) {
        guard let start = text.range(of: markStart),
              let end = text.range(of: markEnd, range: start.upperBound..<text.endIndex)
        else { return (nil, text) }
        let level = ConsoleLevel(rawValue: String(text[start.upperBound..<end.lowerBound]))
        return (level, String(text[..<start.lowerBound] + text[end.upperBound...]))
    }

    /// The level that a program states in the text of a line, or ``log`` when it states none.
    ///
    /// A pipe carries no level, and stderr doesn't mean an error: git, npm and others write their
    /// progress there. So this goes by how the tools that the app runs word a warning or an error, and
    /// never by the pipe.
    static func stated(in text: String) -> ConsoleLevel {
        let text = text.contains("\u{1B}") ? text.removingTerminalCodes : text
        for (words, pattern, level) in statements
        where words.contains(where: text.contains)
            && text.range(of: pattern, options: .regularExpression) != nil {
            return level
        }
        return .log
    }

    /// The names of guest processes that the app puts before a line, such as `[astro] `.
    private static let tags = #"^(?:\[[\w:-]+\] )*\s*"#

    /// What to look for, most severe first. The plain words are a quick test, because most lines
    /// have none of them and a log can have thousands of lines.
    private static let statements: [(words: [String], pattern: String, level: ConsoleLevel)] = [
        // Astro, esbuild and cf put the level in brackets; npm, git and Node put it first; tsc and
        // `astro check` put it after the place in the file.
        (["ERROR]", "✘"], #"\[ERROR\]|✘"#, .error),
        (["npm ERR!", "npm error"], tags + #"npm (?:ERR!|error\b)"#, .error),
        (["rror: ", "rror ["], tags + #"(?:Uncaught )?(?:error|[A-Z]\w*Error|Error)(?: \[\w+\])?: "#, .error),
        (["fatal: "], tags + "fatal: ", .error),
        ([#"{"error":{"#], tags + #"\{"error":\{"#, .error),
        (["error TS", "error ts("], #"\berror (?:TS\d|ts\()"#, .error),
        (["WARN]", "WARNING]"], #"\[WARN(?:ING)?\]"#, .warn),
        (["npm WARN", "npm warn"], tags + #"npm (?:WARN|warn)\b"#, .warn),
        (["arning: "], tags + #"(?:\(node:\d+\) )?(?:\[\w+\] )?\w*[Ww]arning: "#, .warn),
        (["warning ts("], #"\bwarning ts\("#, .warn),
        (["DEBUG]"], #"\[DEBUG\]"#, .debug),
        (["INFO]"], #"\[INFO\]"#, .info),
    ]
}
