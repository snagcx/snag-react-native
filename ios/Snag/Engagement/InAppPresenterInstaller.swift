import Foundation

/// Attaches the platform's default presenter (SwiftUI overlay window on iOS) unless one is already set.
enum InAppPresenterInstaller {
    @MainActor static var factory: ((SnagCore) -> InAppPresenting)? = {
        #if canImport(UIKit)
        return { core in OverlayInAppPresenter(core: core) }
        #else
        return nil
        #endif
    }()

    @MainActor static func install(on core: SnagCore) {
        guard core.inApp.presenter == nil, let make = factory else { return }
        core.inApp.presenter = make(core)
    }
}
