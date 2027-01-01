import Foundation

/// The form that Windows has for HTML on the clipboard: a header with the places of the parts, in bytes
/// (https://learn.microsoft.com/windows/win32/dataxchg/html-clipboard-format).
public enum ClipboardHTML {
    /// The bytes for the format with the name `HTML Format`.
    public static func data(for html: String) -> Data {
        let (start, end) = ("<html><body>\r\n<!--StartFragment-->", "<!--EndFragment-->\r\n</body></html>")
        func header(_ places: [Int]) -> String {
            let names = ["StartHTML", "EndHTML", "StartFragment", "EndFragment"]
            return "Version:0.9\r\n" + zip(names, places).map { name, place in
                let digits = String(place)
                return "\(name):\(String(repeating: "0", count: 10 - digits.count))\(digits)\r\n"
            }.joined()
        }
        let first = header([0, 0, 0, 0]).utf8.count
        let fragment = first + start.utf8.count
        let places = [first, fragment + html.utf8.count + end.utf8.count, fragment, fragment + html.utf8.count]
        return Data((header(places) + start + html + end).utf8)
    }
}
