import Foundation
#if canImport(UIKit)
import UIKit
#endif

struct DeviceInfo: Encodable, Equatable {
    var platform = "ios"
    var deviceId: String?
    var model: String
    var osVersion: String
    var appVersion: String
    /// "store", "test" (TestFlight, ad hoc or enterprise) or "debug" (simulator or development-signed).
    var buildType: String
    var sdkVersion: String
    var locale: String
    var timezone: String
    var country: String

    enum CodingKeys: String, CodingKey {
        case platform, model, locale, timezone, country
        case deviceId = "device_id", osVersion = "os_version", appVersion = "app_version", sdkVersion = "sdk_version"
        case buildType = "build_type"
    }

    static func current(deviceId: String?) -> DeviceInfo {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if canImport(UIKit)
        let osName = "iOS"
        #else
        let osName = "macOS"
        #endif
        return DeviceInfo(
            deviceId: deviceId,
            model: hardwareModel(),
            osVersion: "\(osName) \(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : ""),
            appVersion: build.map { version.isEmpty ? $0 : "\(version) (\($0))" } ?? version,
            buildType: buildType(),
            sdkVersion: Snag.sdkVersion,
            locale: Locale.preferredLanguages.first ?? Locale.current.identifier.replacingOccurrences(of: "_", with: "-"),
            timezone: TimeZone.current.identifier,
            country: regionCode())
    }

    static func buildType() -> String {
        #if targetEnvironment(simulator)
        return "debug"
        #else
        if let profile = provisioningProfile() {
            // Development builds can be debugged; ad hoc and enterprise builds can't.
            let ents = profile["Entitlements"] as? [String: Any]
            return (ents?["get-task-allow"] as? Bool) == true ? "debug" : "test"
        }
        // App Store and TestFlight builds have no embedded profile; TestFlight's receipt is a sandbox receipt.
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? "test" : "store"
        #endif
    }

    /// The app's embedded.mobileprovision as a dictionary; nil for App Store, TestFlight and simulator builds.
    static func provisioningProfile() -> [String: Any]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<plist"), let end = text.range(of: "</plist>") else { return nil }
        let plist = Data(text[start.lowerBound..<end.upperBound].utf8)
        return try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
    }

    /// e.g. "iPhone16,1" (the dashboard maps it to a marketing name). Simulators report the simulated model.
    static func hardwareModel() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim }
        var sys = utsname()
        uname(&sys)
        return withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
    }

    private static func regionCode() -> String {
        let code: String?
        if #available(iOS 16, macOS 13, *) { code = Locale.current.region?.identifier } else { code = Locale.current.regionCode }
        guard let code, code.count == 2 else { return "" }
        return code.uppercased()
    }
}
