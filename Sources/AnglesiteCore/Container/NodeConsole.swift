import Foundation

/// Carries the levels of a Node program's `console` across the pipe to the log.
///
/// Node writes `console.warn`, `console.error`, `console.assert` and `console.trace` to the same pipe,
/// and the pipe has no levels. So each Node program that the app runs in the container first loads
/// ``script``, which puts the mark of ``ConsoleLevel/marking(_:)`` on those lines. stdout stays as the
/// program wrote it, because it can be a result, such as a report in JSON.
///
/// Two programs write all their messages with `console.error`, and keep stdout for results, so a mark
/// would show each as an error. `cf` is one: the script leaves it as it is. The MCP sidecar is the
/// other: it doesn't get the script.
public enum NodeConsole {
    /// `environment` with the script added to its `NODE_OPTIONS`.
    public static func adding(to environment: [String: String]) -> [String: String] {
        environment.merging(["NODE_OPTIONS": option]) { "\($0) \($1)" }
    }

    /// The Node option that loads ``script``. A data URL needs no file in the container's image, so the
    /// script is always the one of this app's version.
    static let option = "--import=data:text/javascript;base64,\(Data(script.utf8).base64EncodedString())"

    static let script = #"""
        let level;
        if (!/\/(cf|cloudflare)$/.test(process.argv[1] ?? "")) {
          for (const name of ["warn", "error", "assert", "trace"]) {
            const original = console[name];
            console[name] = function (...data) {
              if (level) return original.apply(this, data);
              level = name;
              const out = process.stderr;
              const write = out.write;
              out.write = function (chunk, ...rest) {
                const text = typeof chunk === "string" ? chunk.replace(/^(?=.)/gm, `\x1b]anglesite;${level}\x07`) : chunk;
                return write.call(this, text, ...rest);
              };
              try {
                return original.apply(this, data);
              } finally {
                out.write = write;
                level = undefined;
              }
            };
          }
        }
        //# sourceURL=anglesite:console
        """#
}
