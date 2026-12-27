/// What the computer that runs the tests has, for `.enabled(if:)`.
public enum HostPlatform {
    /// POSIX signals, permission bits and file names. The container's scripts need them, so a suite
    /// that runs such a script on the host itself cannot run on Windows (#568). In the app they run
    /// in the Linux guest.
    #if os(Windows)
    public static let isPOSIX = false
    #else
    public static let isPOSIX = true
    #endif
}
