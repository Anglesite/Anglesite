#if os(Windows)
@testable import AnglesiteCore

/// The helpers in this target start programs like the app does, because `Foundation.Process` gives a
/// child the open files of every test that runs at the same time (#568).
typealias Process = WindowsProcess
#endif
