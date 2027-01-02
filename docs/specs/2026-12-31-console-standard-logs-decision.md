# Logs follow the console standard

**Date:** 2026-12-31
**Status:** current
**Issue:** — (owner decision)

The owner decided on 2026-12-31:

> Logs should follow the console standard https://console.spec.whatwg.org

This record says what that means for a log that isn't in a browser: the app's `LogCenter`, the views
that show it, and the programs that write to it through a pipe.

## Decision

1. **Each line has a level.** `ConsoleLevel` has the standard's own names, and `severity` is the
   standard's [table of four groups](https://console.spec.whatwg.org/#loglevel-severity): log, info,
   warn, error. Readers filter by group and mark a line by group. They never go by the pipe.
2. **The app's own lines state their level.** `error` is for something that was asked for and didn't
   happen. `warn` is for work that goes on without a part, or that is tried again later. `info` is for a
   step or a result. Such a line goes to the pipe that Node uses for its level.
3. **stderr isn't an error.** git, npm and others write their progress there. A program's line gets the
   level that it carries in a mark (4), or the one that its text states in a form that we know, such as
   `[WARN]`, `npm error` or `fatal:`. All others are `log`.
4. **A level crosses a pipe as a mark.** A pipe has only text, so `ConsoleLevel.marking(_:)` puts the
   level in an escape sequence that a terminal doesn't show, and `LogCenter` takes it out. A mark goes
   only on stderr. stdout can be a program's result, such as a JSON report, so it stays as it was.
5. **Node programs in the container mark their lines.** Node writes `console.warn` and `console.error`
   to one pipe with no levels, so the app adds a small script (`NodeConsole`) that marks them. Two
   programs are left out, because they write every message with `console.error` to keep stdout for
   results: `cf` and the MCP sidecar. Their lines get the level that the text states (3).
6. **Our own JavaScript uses the method that fits**, by the same rule as the app's lines (2). A Worker's
   `console` calls also give each line its level in Cloudflare's Workers Logs.

## What the standard has, and what this has

| Standard | Here |
|---|---|
| `log`, `debug`, `trace`, `info`, `warn`, `error`, `assert` | A level each |
| The four groups of levels | The filters of the Debug pane, and the symbol of each line |
| `clear` | The Debug pane's Clear button |
| `group`, `groupEnd` | A step of the app's own work (`LogCenter.step`), such as "publish" or "build". The Debug pane opens and closes it |
| `groupCollapsed` | Not used: each group starts open, so that it can't hide an error |
| `time`, `timeEnd` | Each step says how long it took when it ends, also when it fails |
| `count`, `countReset`, `timeLog` | Not used by the app. A program prints them as plain lines. The Debug pane counts a line that repeats |
| `%s` and the other format specifiers | Not needed: Swift and JavaScript put values in the text before it is logged |
| `table` | Not as a table: a program draws it as text |
| `dir`, `dirxml` | Don't fit. They show a live object or element, and the log holds only text |

Code that takes a program's output from the log leaves out the lines that start and end a step
(`isStepMark`), because the app wrote them.

A program's own groups, as Node prints them, stay indented text: the log doesn't guess where they end.

## What doesn't change

- Code that reads log lines to learn that something is ready or has failed reads the same text from the
  same pipe.
- A log line holds no more than before. A level says nothing about the site, the account or the owner.
- Apple's unified log keeps its own levels. `LogCenter` doesn't write to it.
