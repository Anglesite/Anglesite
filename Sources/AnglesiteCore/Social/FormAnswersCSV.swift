import Foundation

/// The answers to one form as a CSV file for a spreadsheet (#2946): a row for each message, the newest
/// first, and a column for each question.
///
/// A visitor writes the answers, and a spreadsheet runs a cell that starts like a formula. So such a
/// cell gets an apostrophe in front, which spreadsheets show or hide but never run
/// ([OWASP](https://community.owasp.org/attacks/CSV_Injection)).
struct FormAnswersCSV {
    /// The title of the column with the time.
    let received: String
    /// What a check box that is on has in its column.
    let yes: String
    /// What a check box that is off has in its column.
    let no: String
    var timeZone = TimeZone.current

    /// The file's text. It starts with a byte order mark, because Excel reads other languages wrongly
    /// without one.
    ///
    /// - Parameters:
    ///   - messages: The messages of one form.
    ///   - form: The form as it is now; `nil` when the owner deleted it. A question that isn't in it any
    ///     more has its column after the others.
    func text(_ messages: [InboxKVClient.Submission], form: SiteForm?) -> String {
        let answers = messages.map(\.answersByField)
        var columns = (form?.fields ?? []).map { (id: $0.id, label: $0.label) }
        for answer in answers.joined() where !columns.contains(where: { $0.id == answer.field }) {
            columns.append((answer.field, answer.label))
        }
        let rows = zip(messages, answers).map { message, answers in
            [time(of: message)] + columns.map { column in answers.first { $0.field == column.id }.map(text) ?? "" }
        }
        return "\u{FEFF}" + ([[received] + columns.map(\.label)] + rows)
            .map { $0.map(Self.cell).joined(separator: ",") + "\r\n" }.joined()
    }

    private func text(_ answer: FormAnswer) -> String {
        switch answer.value {
        case .text(let text): text
        case .choices(let choices): choices.joined(separator: ", ")
        case .checked(let checked): checked ? yes : no
        }
    }

    /// In a shape that spreadsheets read as a date in every language.
    private func time(of message: InboxKVClient.Submission) -> String {
        guard let date = FormMessagesModel.date(of: message) else { return message.receivedAt }
        return date.formatted(
            .verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone, calendar: Calendar(identifier: .gregorian)))
    }

    /// One cell, always in quotes.
    ///
    /// Many countries use a semicolon between cells, and a spreadsheet there splits this file at those in
    /// an answer, and at its line breaks. So what follows one is made safe too.
    static func cell(_ text: String) -> String {
        // By scalar, because `\r\n` is one character.
        let formula = /(^|[;\t\r\n])([\s"']*)([=+\-@＝＋－＠])/.matchingSemantics(.unicodeScalar)
        let safe = text.replacing(formula) { "\($0.1)\($0.2)'\($0.3)" }
        let start = safe.unicodeScalars.first.map { ["\t", "\r", "\n"].contains($0) } == true ? "'" : ""
        return "\"\(start)\(safe.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}
