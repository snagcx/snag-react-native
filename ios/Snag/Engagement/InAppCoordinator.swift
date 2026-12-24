import Foundation

/// Renders in-app messages. The iOS SDK ships a SwiftUI presenter; tests inject a fake.
@MainActor
protocol InAppPresenting: AnyObject {
    /// Show `message`; call `finish` exactly once with the outcome.
    func present(_ message: SnagInAppMessage, finish: @escaping @MainActor (InAppOutcome) -> Void)
    func dismissCurrent()
    /// Called when a message is queued, so the presenter can start loading what it needs (images).
    func prefetch(_ message: SnagInAppMessage)
}

extension InAppPresenting {
    func prefetch(_ message: SnagInAppMessage) {}
}

enum InAppOutcome: Equatable {
    case clicked(buttonIndex: Int)
    case dismissed
    /// Survey answer: index of the chosen option (NPS/rating: the score).
    case answered(index: Int, value: String, comment: String)
    /// The store's review sheet was requested (we can't know if the user rated).
    case reviewRequested
    case offerRedeemed
}

/// Queues in-app messages from `GET /sdk/inapp` and realtime pushes, shows one at a time, and reports
/// shown/clicked/dismissed back so the dashboard's open and click rates are real.
@MainActor
final class InAppCoordinator {
    /// Weak: the core owns this coordinator.
    private weak var core: SnagCore?
    var presenter: InAppPresenting?
    private var queue: [SnagInAppMessage] = []
    private var seen = Set<String>()
    private(set) var current: SnagInAppMessage?
    /// Each presentation gets a number; only its own first `finish` counts, so a message reports one outcome and a
    /// late callback can't end the next message.
    private var presentation = 0
    var paused = false { didSet { if !paused { showNext() } } }
    /// Injectable clock, for expiry.
    var now: () -> Date = Date.init

    init(core: SnagCore) {
        self.core = core
    }

    /// The user logged out or switched: their queued and on-screen messages go, unreported.
    func userChanged() {
        queue = []
        seen = []
        if current != nil {
            current = nil
            presentation += 1 // the old message's finish callback is ignored
            presenter?.dismissCurrent()
        }
    }

    func receive(_ messages: [SnagInAppMessage]) {
        let now = self.now()
        for m in messages where !seen.contains(m.id) && (m.expiresAt ?? .distantFuture) > now {
            seen.insert(m.id)
            queue.append(m)
            presenter?.prefetch(m)
        }
        showNext()
    }

    func refresh() async {
        guard let core else { return }
        let g = core.api.generation
        do {
            let messages = try await core.engagement.pendingInApp()
            guard core.api.generation == g else { return } // fetched for a previous user
            receive(messages)
        }
        catch { Log.info("Couldn't fetch in-app messages: \(error.localizedDescription)") }
    }

    func showNext() {
        guard current == nil, !paused, let presenter, let core, !queue.isEmpty else { return }
        let m = queue.removeFirst()
        // It may have expired while it waited (onboarding, background, another message on screen).
        if let exp = m.expiresAt, exp <= now() { showNext(); return }
        if let filter = core.shouldShowInApp.get(), !filter(m) {
            // The app declined it for now; it stays pending server-side and comes back on the next fetch.
            seen.remove(m.id)
            showNext()
            return
        }
        current = m
        presentation += 1
        let id = presentation
        report(m, "shown")
        presenter.present(m) { [weak self] outcome in self?.finished(m, outcome, presentation: id) }
    }

    private func finished(_ m: SnagInAppMessage, _ outcome: InAppOutcome, presentation id: Int) {
        guard id == presentation, current?.id == m.id else { return } // already finished, or a previous user's
        presentation += 1
        switch outcome {
        case .clicked(let i):
            report(m, "clicked", buttonIndex: i)
            if m.buttons.indices.contains(i) { perform(m.buttons[i].action, message: m) }
        case .dismissed:
            report(m, "dismissed")
        case .answered(let index, let value, let comment):
            report(m, "clicked", buttonIndex: index)
            var props: [String: JSONValue] = ["message_id": .string(m.id), "answer": .string(value),
                                              "question_type": .string(m.survey?.kind.rawValue ?? "")]
            if let s = m.survey, s.kind != .choice { props["score"] = .int(index) }
            if !comment.isEmpty { props["comment"] = .string(comment) }
            Snag.track("survey_answered", properties: props)
        case .reviewRequested:
            break // "shown" already tracked review_prompt_shown server-side
        case .offerRedeemed:
            report(m, "clicked", buttonIndex: 0)
        }
        current = nil
        // Let the dismissal animation finish before the next message.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            self.showNext()
        }
    }

    func perform(_ action: SnagInAppMessage.Button.Action, message: SnagInAppMessage?) {
        switch action {
        case .deepLink(let url?):
            // snag://referrals… opens the referral sheet or claims a code, before the app's handler sees it.
            if url.scheme?.lowercased() == "snag", Snag.referrals.handle(url: url) { return }
            if let handler = core?.onDeepLink.get(), handler(url) { return }
            Platform.open(url)
        case .deepLink(nil), .dismiss:
            break
        case .paywall(let placement):
            if let handler = core?.onPaywallRequested.get() { handler(placement) }
            else { Log.warning("A message asked to open the paywall, but Snag.onPaywallRequested isn't set") }
        case .openChat:
            Platform.openMessenger()
        }
    }

    private func report(_ m: SnagInAppMessage, _ type: String, buttonIndex: Int? = nil) {
        guard let api = core?.engagement else { return }
        Task { try? await api.report(m.id, type, buttonIndex: buttonIndex) }
    }
}

/// Small platform shims so the coordinator stays testable on macOS.
enum Platform {
    @MainActor static var openURLHook: ((URL) -> Void)?
    @MainActor static var openMessengerHook: (() -> Void)?

    @MainActor static func open(_ url: URL) {
        if let hook = openURLHook { hook(url); return }
        #if canImport(UIKit)
        UIApplicationShim.open(url)
        #endif
    }

    @MainActor static func openMessenger() {
        if let hook = openMessengerHook { hook(); return }
        #if canImport(UIKit)
        Snag.presentMessenger()
        #endif
    }
}

#if canImport(UIKit)
import UIKit
enum UIApplicationShim {
    @MainActor static func open(_ url: URL) { UIApplication.shared.open(url) }
}
#endif
