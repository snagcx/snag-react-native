import Foundation
#if os(iOS) && !targetEnvironment(macCatalyst)
import StoreKit
#if canImport(AdAttributionKit)
import AdAttributionKit
#endif
#endif

/// Sets conversion values with SKAdNetwork (and AdAttributionKit on iOS 17.4+). Never calls
/// `registerAppForAdNetworkAttribution()`. A no-op on Mac Catalyst, iOS apps on Mac, visionOS, macOS and App Clips.
struct SystemConversionValueUpdater: ConversionValueUpdater {
    func update(_ u: ConversionUpdate, completion: @escaping @Sendable (Bool) -> Void) {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard Self.supported else { completion(false); return }
        let fine = min(max(u.fine, 0), 63)
        if #available(iOS 16.1, *) {
            let coarse: SKAdNetwork.CoarseConversionValue
            switch u.coarse {
            case .low: coarse = .low
            case .medium: coarse = .medium
            case .high: coarse = .high
            }
            SKAdNetwork.updatePostbackConversionValue(fine, coarseValue: coarse, lockWindow: u.lock) { error in
                if let error { Log.debug("SKAN update failed: \(error.localizedDescription)") }
                completion(error == nil)
            }
        } else if u.window == 0 {
            // SKAN 3: fine value only, and only the first window means anything.
            Legacy.update(fine, completion: completion)
        } else {
            completion(false)
        }
        #if canImport(AdAttributionKit)
        if #available(iOS 17.4, *) {
            let coarse: AdAttributionKit.CoarseConversionValue
            switch u.coarse {
            case .low: coarse = .low
            case .medium: coarse = .medium
            case .high: coarse = .high
            }
            let lock = u.lock
            AAKQueue.enqueue {
                do {
                    try await Postback.updateConversionValue(fine, coarseConversionValue: coarse, lockPostback: lock)
                    return true
                } catch {
                    Log.debug("AdAttributionKit update failed: \(error.localizedDescription)")
                    return false
                }
            }
        }
        #endif
        #else
        completion(false)
        #endif
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// Not in App Clips (Info.plist `NSAppClip`) or iOS apps running on a Mac / Vision Pro.
    static let supported: Bool = {
        if ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp { return false }
        if Bundle.main.object(forInfoDictionaryKey: "NSAppClip") != nil { return false }
        return true
    }()

    /// iOS 15.0–16.0 calls. Marked deprecated so the compiler doesn't warn about the deprecated APIs inside.
    private enum Legacy {
        @available(iOS, deprecated: 16.1)
        static func update(_ fine: Int, completion: @escaping @Sendable (Bool) -> Void) {
            if #available(iOS 15.4, *) {
                SKAdNetwork.updatePostbackConversionValue(fine) { error in completion(error == nil) }
            } else {
                SKAdNetwork.updateConversionValue(fine)
                completion(true)
            }
        }
    }
    #endif
}

/// AdAttributionKit updates run one after another, in the order the engine decided them (a later, higher value must
/// never be overtaken by an earlier one). Records whether the last update succeeded.
enum AAKQueue {
    private static let tail = Locked<Task<Void, Never>?>(nil)
    static let lastSucceeded = Locked<Bool?>(nil)

    static func enqueue(_ work: @escaping @Sendable () async -> Bool) {
        tail.update { prev in
            let previous = prev
            prev = Task.detached(priority: .utility) {
                await previous?.value
                lastSucceeded.set(await work())
            }
        }
    }

    /// Waits for every queued update (tests).
    static func drain() async { await tail.get()?.value }
}
