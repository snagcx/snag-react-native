#if canImport(UIKit)
import StoreKit
import SwiftUI

extension Snag {
    /// Shows the cancel-intent survey configured in the dashboard, then the response for the chosen reason
    /// (retention offer, pause, chat or help article). If the user still wants to cancel, it opens the App Store's
    /// subscription settings. Call it from your "Cancel subscription" button.
    @MainActor
    public static func presentCancelFlow(from presenter: UIViewController? = nil,
                                         completion: (@MainActor @Sendable (SnagCancelFlowResult) -> Void)? = nil) {
        guard let core = current else { completion?(.dismissed); return }
        guard let host = presenter ?? topViewController() else { completion?(.dismissed); return }
        let settings = core.remoteSettings.get()
        // Weak: the hosting controller owns this view and its closure, so a strong capture never deallocated it.
        weak var vc: UIViewController?
        let view = CancelFlowView(core: core) { result in
            vc?.dismiss(animated: true) {
                if result == .chatting, let id = core.lastCancelConversation.get() { presentMessenger(conversationId: id) }
                completion?(result)
            }
        }
        .environment(\.snagPrimary, theme.resolvedPrimary(settings))
        .environment(\.snagTheme, theme)
        .tint(theme.resolvedPrimary(settings))
        let hosting = UIHostingController(rootView: view)
        hosting.isModalInPresentation = true
        vc = hosting
        host.present(hosting, animated: true)
    }
}

struct CancelFlowView: View {
    let core: SnagCore
    let done: @MainActor (SnagCancelFlowResult) -> Void
    @State private var flow: SnagCancelFlow?
    @State private var picked: String?
    @State private var comment = ""
    @State private var step: Step = .reasons
    @State private var responseId: Int?
    @State private var busy = false
    @State private var error: String?
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    enum Step: Equatable { case reasons, offer(SnagOffer), pause, article(String), goodbye }

    var body: some View {
        NavigationView {
            Group {
                switch step {
                case .reasons: reasons
                case .offer(let o):
                    ScrollView {
                        OfferSheet(offer: o, core: core, close: { outcome in
                            if outcome == .offerRedeemed { done(.saved) } else { decline() }
                        }, declineLabel: "No thanks, continue to cancel")
                        .padding(16)
                    }
                case .pause: pause
                case .article(let id):
                    ArticleView(articleId: id)
                        .safeAreaInset(edge: .bottom) { continueButton.padding(16).background(.bar) }
                case .goodbye: goodbye
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { done(.dismissed) } } }
        }
        .navigationViewStyle(.stack)
        .task {
            do {
                let f = try await core.engagement.cancelFlow()
                if f.enabled && !f.reasons.isEmpty { flow = f } else { step = .goodbye }
            } catch {
                // Never block cancellation: without the survey, go straight to the store.
                step = .goodbye
            }
        }
    }

    private var reasons: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(flow?.title ?? "Before you go").font(.title3.weight(.bold))
                    if let s = flow?.subtitle, !s.isEmpty { Text(s).foregroundColor(.secondary) }
                }
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(flow?.reasons ?? []) { r in
                    Button { picked = r.key } label: {
                        HStack {
                            Text(r.label).foregroundColor(.primary)
                            Spacer()
                            if picked == r.key { Image(systemName: "checkmark").foregroundColor(primary) }
                        }
                    }
                    .accessibilityAddTraits(picked == r.key ? .isSelected : [])
                }
            }
            if picked != nil {
                Section("Anything else? (optional)") {
                    TextField("Tell us more", text: $comment)
                }
            }
            if let error { Section { Text(error).foregroundColor(.red).font(.footnote) } }
            Section {
                Button(action: submit) {
                    HStack { Spacer(); if busy { ProgressView() } else { Text("Continue").fontWeight(.semibold) }; Spacer() }
                }
                .disabled(picked == nil || busy)
                .accessibilityIdentifier("snag.cancel.continue")
            }
        }
        .overlay { if flow == nil { ProgressView() } }
    }

    private var pause: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "pause.circle.fill").font(.system(size: 54)).foregroundColor(primary)
            Text("Pause instead?").font(.title2.weight(.bold))
            Text("Keep everything you've built and take a break. Your plan resumes on its own.")
                .foregroundColor(.secondary).multilineTextAlignment(.center)
            Spacer()
            Button {
                outcome(accepted: true)
                done(.paused)
            } label: {
                Text("Pause my plan").fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
            }
            continueButton
        }
        .padding(24)
    }

    private var goodbye: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "hand.wave.fill").font(.system(size: 50)).foregroundColor(primary)
            Text("Sorry to see you go").font(.title2.weight(.bold))
            Text("You can cancel in your App Store subscription settings. You keep access until the end of the period you've paid for.")
                .foregroundColor(.secondary).multilineTextAlignment(.center)
            Spacer()
            Button(action: manageSubscriptions) {
                Text("Manage subscription").fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
            }
            .accessibilityIdentifier("snag.cancel.manage")
            Button("Never mind") { done(.dismissed) }.foregroundColor(.secondary)
        }
        .padding(24)
    }

    private var continueButton: some View {
        Button("Continue to cancel") { decline() }.foregroundColor(.secondary).frame(maxWidth: .infinity)
    }

    private func submit() {
        guard let key = picked else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let (id, response) = try await core.engagement.submitCancelReason(key, comment: comment)
                responseId = id
                switch response {
                case .offer(let o): step = .offer(o)
                case .pause: step = .pause
                case .chat(let conv):
                    core.lastCancelConversation.set(conv)
                    done(.chatting)
                case .article(let a?): step = .article(a)
                case .article(nil), .none: step = .goodbye
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func decline() {
        outcome(accepted: false)
        step = .goodbye
    }

    private func outcome(accepted: Bool) {
        guard let id = responseId else { return }
        responseId = nil
        Task { try? await core.engagement.cancelOutcome(responseId: id, accepted: accepted) }
    }

    private func manageSubscriptions() {
        Snag.track("cancel_flow_continued_to_store")
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            done(.proceededToCancel); return
        }
        Task {
            do { try await AppStore.showManageSubscriptions(in: scene) }
            catch { await UIApplication.shared.open(URL(string: "https://apps.apple.com/account/subscriptions")!) }
            done(.proceededToCancel)
        }
    }
}

extension Snag {
    /// Presents one help article (e.g. from a "Learn more" link in your app).
    @MainActor
    public static func presentArticle(id: String, from presenter: UIViewController? = nil) {
        guard let core = current, let host = presenter ?? topViewController() else { return }
        let settings = core.remoteSettings.get()
        let view = ArticleSheet(articleId: id)
            .environment(\.snagPrimary, theme.resolvedPrimary(settings))
            .tint(theme.resolvedPrimary(settings))
        host.present(UIHostingController(rootView: view), animated: true)
    }

    /// Presents the help center on its own (it's also inside the messenger).
    @MainActor
    public static func presentHelpCenter(from presenter: UIViewController? = nil) {
        guard isConfigured, let host = presenter ?? topViewController() else { return }
        host.present(UIHostingController(rootView: SnagHelpCenterView()), animated: true)
    }
}
#endif

#if canImport(UIKit)
struct ArticleSheet: View {
    let articleId: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            ArticleView(articleId: articleId)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close") } }
        }
        .navigationViewStyle(.stack)
    }
}
#endif
