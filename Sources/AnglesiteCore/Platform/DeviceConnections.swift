import Foundation

/// Whether this build can connect an iPhone or iPad with a Mac (#1432).
///
/// The two find each other in iCloud's database, and the helper and the iOS app need an entitlement
/// for that. An iOS app can't read its own entitlements, and without this one, making a `CKContainer`
/// ends the process. So the build setting `ANGLESITE_CLOUDKIT_ENABLED`, which belongs with the
/// entitlements files, goes into the `Info.plist` of both apps.
public enum DeviceConnections {
    static let infoKey = "AnglesiteCloudKitEnabled"

    /// Whether the main bundle says that the entitlement is there.
    public static var areAvailable: Bool { areAvailable(info: Bundle.main.infoDictionary ?? [:]) }

    static func areAvailable(info: [String: Any]) -> Bool { info[infoKey] as? String == "YES" }
}
