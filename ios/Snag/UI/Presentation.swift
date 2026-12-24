#if canImport(UIKit)
import SwiftUI
import UIKit

extension Snag {
    private static let themeBox = Locked(SnagTheme())

    /// Messenger appearance; overrides the colors set in the dashboard.
    public static var theme: SnagTheme {
        get { themeBox.get() }
        set { themeBox.set(newValue) }
    }

    /// When true (default), tapping a reply notification opens the messenger at that conversation, unless you set
    /// `onNotificationOpened` to route it yourself.
    public static var opensMessengerForReplies: Bool {
        get { autoOpen.get() }
        set { autoOpen.set(newValue) }
    }
    static let autoOpen = Locked(true)

    /// Presents the messenger modally over the top-most view controller (UIKit apps, or anywhere).
    @MainActor
    public static func presentMessenger(conversationId: String? = nil, startNewConversation: Bool = false,
                                        from presenter: UIViewController? = nil) {
        guard isConfigured else { Log.error(SnagError.notConfigured.localizedDescription); return }
        guard let host = presenter ?? topViewController() else { Log.error("No view controller to present the messenger from"); return }
        let vc = UIHostingController(rootView: SnagMessengerView(conversationId: conversationId, startNewConversation: startNewConversation))
        vc.modalPresentationStyle = .pageSheet
        if let existing = host as? UIHostingController<SnagMessengerView>, let below = existing.presentingViewController {
            // Replace the open messenger: present from what's under it, once it's gone (not from the dismissed one).
            existing.dismiss(animated: false) { below.present(vc, animated: true) }
        } else {
            host.present(vc, animated: true)
        }
    }

    @MainActor
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    /// Called by `handleNotification` for reply pushes when the app hasn't taken over routing.
    @MainActor
    static func openReplyIfNeeded(_ n: SnagNotification) {
        guard autoOpen.get(), n.kind == .reply, let id = n.conversationId else { return }
        if MessengerRoot.openCount > 0 {
            NotificationCenter.default.post(name: MessengerRoot.openConversation, object: id)
        } else {
            presentMessenger(conversationId: id)
        }
    }
}

public extension View {
    /// Presents the Snag messenger as a sheet.
    func snagMessenger(isPresented: Binding<Bool>, conversationId: String? = nil) -> some View {
        sheet(isPresented: isPresented) { SnagMessengerView(conversationId: conversationId) }
    }
}
#endif
