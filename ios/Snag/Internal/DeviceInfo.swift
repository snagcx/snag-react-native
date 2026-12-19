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
    var sdkVersion: String
    var locale: String
    var timezone: String
    var country: String

    enum CodingKeys: String, CodingKey {
        case platform, model, locale, timezone, country
        case deviceId = "device_id", osVersion = "os_version", appVersion = "app_version", sdkVersion = "sdk_version"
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
            sdkVersion: Snag.sdkVersion,
            locale: Locale.preferredLanguages.first ?? Locale.current.identifier.replacingOccurrences(of: "_", with: "-"),
            timezone: TimeZone.current.identifier,
            country: regionCode())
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
