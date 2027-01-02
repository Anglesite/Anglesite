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
    /// The name of a group of lines. The lines in it name it in ``LogCenter/LogLine/groups``.
    case group
    /// Something that happened as it should: a step done, a result.
    case info
    /// How long something took.
    case timeEnd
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
        case .log, .debug, .trace, .group: .log
        case .info, .timeEnd: .info
        case .warn: .warn
        case .error, .assert: .error
        }
    }

    /// The pipe that Node writes this level to, so that the app's own lines use the pipes in the
    /// same way as the programs it runs.
    var stream: LogCenter.Stream {
        switch self {
        case .log, .debug, .group, .info, .timeEnd: .stdout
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

    /// `text`, which can have more than one line, without its marks.
    static func removingMarks(from text: String) -> String {
        guard text.contains(markStart) else { return text }
        return text.replacing(#/\x1b\]anglesite;\w*\x07/#, with: "")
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

    /// What can come before the level: the names of guest processes that the app puts there, such as
    /// `[astro] `, and the word that git puts before a line of the server. A level in the middle of a
    /// line is part of its text, such as a page in a reply of the MCP server.
    private static let lead = #"^(?:\[[\w:-]+\] )*\s*(?:remote: )?"#

    /// ``lead``, with the time and the symbol that Astro and cf put before a level in brackets.
    private static let bracketLead = lead + #"(?:\d{1,2}:\d\d:\d\d(?: [AP]M)? )?(?:[✘▲] ?)?"#

    /// What to look for, most severe first. The plain words are a quick test, because most lines
    /// have none of them and a log can have thousands of lines.
    private static let statements: [(words: [String], pattern: String, level: ConsoleLevel)] = [
        // Astro, esbuild and cf put the level in brackets; npm, git and Node put it first; tsc and
        // `astro check` put it after the place in the file.
        (["ERROR]", "✘"], bracketLead + #"(?:\[ERROR\]|(?<=✘|✘ ))"#, .error),
        (["npm ERR!", "npm error"], lead + #"npm (?:ERR!|error\b)"#, .error),
        (["rror: ", "rror [", "ERROR: "],
         lead + #"(?:Uncaught )?(?:error|ERROR|[A-Z]\w*Error|Error)(?: \[\w+\])?: "#, .error),
        (["error during build:"], lead + "error during build:", .error),
        (["fatal: "], lead + "fatal: ", .error),
        ([": not found", "command not found"], lead + #"sh: (?:line )?\d+: .+: (?:command )?not found$"#, .error),
        ([#"{"error":{"#], lead + #"\{"error":\{"#, .error),
        (["error TS", "error ts("], #"\berror (?:TS\d|ts\()"#, .error),
        (["WARN]", "WARNING]"], bracketLead + #"\[WARN(?:ING)?\]"#, .warn),
        (["npm WARN", "npm warn"], lead + #"npm (?:WARN|warn)\b"#, .warn),
        (["arning: ", "WARNING: "], lead + #"(?:\(node:\d+\) )?(?:\[\w+\] )?(?:\w*[Ww]arning|WARNING): "#, .warn),
        (["warning ts("], #"\bwarning ts\("#, .warn),
        (["DEBUG]"], bracketLead + #"\[DEBUG\]"#, .debug),
        (["INFO]"], bracketLead + #"\[INFO\]"#, .info),
    ]
}
