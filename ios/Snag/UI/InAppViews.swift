#if canImport(UIKit)
import StoreKit
import SwiftUI
import UIKit

/// Shows in-app messages in their own window above the app, so they never disturb the app's navigation.
@MainActor
final class OverlayInAppPresenter: InAppPresenting {
    private let core: SnagCore
    private var window: UIWindow?

    private var arrivals: [String: Date] = [:]
    private var waiting: String?

    init(core: SnagCore) { self.core = core }

    func prefetch(_ message: SnagInAppMessage) {
        guard message.format == .image, let url = message.imageURL else { return }
        arrivals[message.id] = Date()
        ImageLoader.shared.prefetch(url)
    }

    func present(_ message: SnagInAppMessage, finish: @escaping @MainActor (InAppOutcome) -> Void) {
        // Image popups: wait for the picture (at most 3 s from arrival) so it doesn't pop in after the card.
        if message.format == .image, let url = message.imageURL, ImageLoader.shared.cached(url) == nil {
            let left = 3 - Date().timeIntervalSince(arrivals[message.id] ?? Date())
            if left > 0 {
                waiting = message.id
                Task { @MainActor [weak self] in
                    await ImageLoader.shared.waitFor(url, timeout: left)
                    guard let self, self.waiting == message.id else { return }
                    self.waiting = nil
                    self.show(message, finish: finish)
                }
                return
            }
        }
        show(message, finish: finish)
    }

    private func show(_ message: SnagInAppMessage, finish: @escaping @MainActor (InAppOutcome) -> Void) {
        arrivals[message.id] = nil
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { finish(.dismissed); return }

        if message.format == .reviewPrompt {
            if #available(iOS 16, *) { AppStore.requestReview(in: scene) } else { SKStoreReviewController.requestReview(in: scene) }
            finish(.reviewRequested)
            return
        }

        let settings = core.remoteSettings.get()
        let theme = Snag.theme
        let w = PassthroughWindow(windowScene: scene)
        w.passthrough = message.format == .banner
        let host = UIHostingController(rootView:
            InAppHost(message: message, core: core, onBannerFrame: { [weak w] frame in w?.bannerFrame = frame }) { [weak self] outcome in
                self?.teardown()
                finish(outcome)
            }
            .environment(\.snagTheme, theme)
            .environment(\.snagPrimary, theme.resolvedPrimary(settings))
            .tint(theme.resolvedPrimary(settings))
            .preferredColorScheme(theme.resolvedScheme(settings)))
        host.view.backgroundColor = .clear
        w.windowLevel = .alert - 1
        w.rootViewController = host
        w.isHidden = false
        window = w
    }

    func dismissCurrent() { waiting = nil; teardown() }

    private func teardown() {
        window?.isHidden = true
        window = nil
    }
}

/// Lets touches outside a banner reach the app underneath.
///
/// The banner reports where it is, and only touches inside that rectangle stay in this window. Asking UIKit which
/// view was hit doesn't work for this: since iOS 18 a touch on SwiftUI content can report the hosting view itself,
/// the same answer as a touch on empty space, so banner taps were handed to the app and lost.
final class PassthroughWindow: UIWindow {
    var passthrough = false
    /// The banner's card, relative to this window's safe area. Null until it has been laid out.
    var bannerFrame: CGRect = .null
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard passthrough else { return hit }
        let card = bannerFrame.offsetBy(dx: safeAreaInsets.left, dy: safeAreaInsets.top)
        return card.contains(point) ? hit : nil
    }
}

/// The banner card's frame, reported up to the window that hosts it. It is measured inside the banner's own
/// layout, which fills the window's safe area, and not in window coordinates: those follow the slide-in animation
/// and report the card where it starts, above the screen.
struct BannerFrameKey: PreferenceKey {
    static let space = "cx.snag.banner"
    static let defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

struct InAppHost: View {
    let message: SnagInAppMessage
    let core: SnagCore
    /// Where the banner's card is, for the window's touch handling (banners only).
    var onBannerFrame: @MainActor (CGRect) -> Void = { _ in }
    let finish: @MainActor (InAppOutcome) -> Void
    @State private var visible = false

    var body: some View {
        ZStack {
            if message.format != .banner {
                Color.black.opacity(visible ? 0.4 : 0).ignoresSafeArea()
                    .onTapGesture { if message.format != .fullscreen { close(.dismissed) } }
                    .accessibilityHidden(true)
            }
            if visible { content.transition(transition) }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: visible)
        .onAppear { visible = true }
        .onPreferenceChange(BannerFrameKey.self) { frame in Task { @MainActor in onBannerFrame(frame) } }
    }

    @ViewBuilder private var content: some View {
        switch message.format {
        case .banner: InAppBanner(message: message, close: close)
        case .card: VStack { Spacer(); InAppCard(message: message, close: close).padding(12) }
        case .fullscreen: InAppFullscreen(message: message, close: close)
        case .image: InAppImagePopup(message: message, close: close).padding(.horizontal, 20)
        case .offer: VStack { Spacer(); OfferSheet(offer: message.offer ?? SnagOffer([:]), message: message, core: core, close: close).padding(12) }
        case .survey: VStack { Spacer(); SurveySheet(message: message, close: close).padding(12) }
        default: InAppModal(message: message, close: close).padding(24)
        }
    }

    private var transition: AnyTransition {
        switch message.format {
        case .banner: return .move(edge: .top).combined(with: .opacity)
        case .card, .offer, .survey: return .move(edge: .bottom).combined(with: .opacity)
        default: return .scale(scale: 0.92).combined(with: .opacity)
        }
    }

    /// Runs once: a double tap during the fade, or the banner timer after a tap, can't report a second outcome.
    private func close(_ outcome: InAppOutcome) {
        guard visible else { return }
        visible = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            finish(outcome)
        }
    }
}

// MARK: - Formats

private struct HeaderImage: View {
    let url: URL?
    var height: CGFloat = 150
    var body: some View {
        if let url {
            AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color(.secondarySystemBackground) }
                .frame(height: height).frame(maxWidth: .infinity).clipped()
                .accessibilityHidden(true)
        }
    }
}

private struct CloseButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundColor(.secondary)
                .frame(width: 30, height: 30).background(Circle().fill(Color(.tertiarySystemFill)))
        }
        .accessibilityLabel("Close")
        .accessibilityIdentifier("snag.inapp.close")
    }
}

struct InAppButtons: View {
    let buttons: [SnagInAppMessage.Button]
    let close: (InAppOutcome) -> Void
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { i, b in
                if i == 0 {
                    Button { close(.clicked(buttonIndex: i)) } label: {
                        Text(b.label.isEmpty ? "OK" : b.label).font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
                    }
                    .accessibilityIdentifier("snag.inapp.primary")
                } else if !b.label.isEmpty {
                    Button { close(.clicked(buttonIndex: i)) } label: {
                        Text(b.label).font(.body).frame(maxWidth: .infinity).padding(.vertical, 10).foregroundColor(.secondary)
                    }
                }
            }
            if buttons.isEmpty {
                Button { close(.dismissed) } label: {
                    Text("OK").font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 13)
                        .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
                }
            }
        }
    }
}

struct InAppModal: View {
    let message: SnagInAppMessage
    let close: (InAppOutcome) -> Void
    var body: some View {
        VStack(spacing: 0) {
            HeaderImage(url: message.imageURL)
            VStack(spacing: 10) {
                Text(message.title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
                    .padding(.horizontal, message.imageURL == nil ? 24 : 0) // clear the close button
                if !message.body.isEmpty { Text(WebLink.markdown(message.body)).font(.body).foregroundColor(.secondary).multilineTextAlignment(.center) }
                InAppButtons(buttons: message.buttons, close: close).padding(.top, 8)
            }
            .padding(20)
            .padding(.top, message.imageURL == nil ? 8 : 0)
        }
        .frame(maxWidth: 400)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .topTrailing) { CloseButton { close(.dismissed) }.padding(10) }
        .shadow(color: .black.opacity(0.2), radius: 24, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

struct InAppCard: View {
    let message: SnagInAppMessage
    let close: (InAppOutcome) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HeaderImage(url: message.imageURL, height: 130)
            VStack(alignment: .leading, spacing: 8) {
                Text(message.title).font(.headline).padding(.trailing, message.imageURL == nil ? 36 : 0)
                if !message.body.isEmpty { Text(WebLink.markdown(message.body)).font(.subheadline).foregroundColor(.secondary) }
                InAppButtons(buttons: message.buttons, close: close).padding(.top, 6)
            }
            .padding(18)
        }
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .topTrailing) { CloseButton { close(.dismissed) }.padding(10) }
        .shadow(color: .black.opacity(0.18), radius: 20, y: 6)
        .accessibilityAddTraits(.isModal)
    }
}

struct InAppFullscreen: View {
    let message: SnagInAppMessage
    let close: (InAppOutcome) -> Void
    var body: some View {
        VStack(spacing: 0) {
            HeaderImage(url: message.imageURL, height: 280)
            VStack(spacing: 14) {
                Spacer(minLength: 12)
                Text(message.title).font(.largeTitle.weight(.bold)).multilineTextAlignment(.center)
                if !message.body.isEmpty { Text(WebLink.markdown(message.body)).font(.body).foregroundColor(.secondary).multilineTextAlignment(.center) }
                Spacer()
                InAppButtons(buttons: message.buttons, close: close)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
        .overlay(alignment: .topTrailing) { CloseButton { close(.dismissed) }.padding(16) }
        .accessibilityAddTraits(.isModal)
    }
}

/// The picture is the message: the image at its own shape (never cropped) with a bar of buttons under it.
struct InAppImagePopup: View {
    let message: SnagInAppMessage
    let close: (InAppOutcome) -> Void
    @Environment(\.snagPrimary) private var primary
    @State private var image: UIImage?
    @State private var failed = false

    private var aspect: CGFloat {
        if let s = message.imageSize { return s.width / s.height }
        if let i = image, i.size.height > 0 { return i.size.width / i.size.height }
        return 4.0 / 5.0
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width, 400)
            let barHeight: CGFloat = message.buttons.isEmpty ? 0 : 52
            let maxImage = geo.size.height * 0.7
            let natural = width / aspect
            VStack(spacing: 0) {
                picture.frame(width: width, height: min(natural, maxImage))
                    .contentShape(Rectangle())
                    .onTapGesture { if let i = message.imageTapButtonIndex { close(.clicked(buttonIndex: i)) } }
                    .accessibilityElement()
                    .accessibilityLabel(message.title)
                    .accessibilityAddTraits(message.imageTapButtonIndex == nil ? .isImage : [.isImage, .isButton])
                if !message.buttons.isEmpty { buttonBar.frame(height: barHeight) }
            }
            .frame(width: width)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if message.imageShowsCloseButton { CloseButton { close(.dismissed) }.padding(10) }
            }
            .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .task { await load() }
    }

    @ViewBuilder private var picture: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.secondarySystemBackground))
        } else {
            ZStack {
                Color(.secondarySystemBackground)
                if failed {
                    Text(message.title).font(.title3.weight(.semibold)).multilineTextAlignment(.center).padding(24)
                } else {
                    ProgressView()
                }
            }
        }
    }

    private var buttonBar: some View {
        let shown = Array(message.buttons.prefix(3).enumerated())
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                ForEach(shown, id: \.offset) { i, b in
                    if i > 0 { Divider() }
                    Button { close(.clicked(buttonIndex: i)) } label: {
                        Text(b.label.isEmpty ? "OK" : b.label)
                            .font(.body.weight(i == message.imagePrimaryButtonIndex ? .semibold : .regular))
                            .foregroundColor(i == message.imagePrimaryButtonIndex ? primary : .primary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier(i == message.imagePrimaryButtonIndex ? "snag.inapp.primary" : "snag.inapp.button.\(i)")
                }
            }
        }
    }

    private func load() async {
        guard let url = message.imageURL else { failed = true; return }
        if let img = ImageLoader.shared.cached(url) { image = img; return }
        if let img = await ImageLoader.shared.load(url) { image = img } else { failed = true }
    }
}

struct InAppBanner: View {
    let message: SnagInAppMessage
    let close: (InAppOutcome) -> Void
    @Environment(\.snagPrimary) private var primary
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bell.badge.fill").foregroundColor(primary).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.title).font(.subheadline.weight(.semibold))
                    if !message.body.isEmpty { Text(message.body).font(.footnote).foregroundColor(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 4)
                if let b = message.buttons.first, !b.label.isEmpty {
                    Text(b.label).font(.footnote.weight(.semibold)).foregroundColor(primary)
                }
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 14, y: 4)
            .background(GeometryReader { g in Color.clear.preference(key: BannerFrameKey.self, value: g.frame(in: .named(BannerFrameKey.space))) })
            .padding(.horizontal, 10)
            .offset(y: min(0, drag))
            .gesture(DragGesture().onChanged { drag = $0.translation.height }.onEnded { v in
                if v.translation.height < -30 { close(.dismissed) } else { drag = 0 }
            })
            .onTapGesture { close(message.buttons.isEmpty ? .dismissed : .clicked(buttonIndex: 0)) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Dismiss") { close(.dismissed) }
            Spacer()
        }
        .coordinateSpace(name: BannerFrameKey.space)
        .task {
            // Cancelled when the banner leaves the screen (e.g. after a tap): then it must not report a dismissal.
            do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            close(.dismissed)
        }
    }
}

struct OfferSheet: View {
    let offer: SnagOffer
    var message: SnagInAppMessage?
    let core: SnagCore
    let close: (InAppOutcome) -> Void
    var declineLabel = "No thanks"
    @State private var busy = false
    @State private var error: String?
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "gift.fill").font(.system(size: 30)).foregroundColor(primary)
                .frame(width: 60, height: 60).background(Circle().fill(primary.opacity(0.12)))
            Text(offer.title.isEmpty ? (message?.title ?? "A special offer") : offer.title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
            if !offer.body.isEmpty { Text(offer.body).font(.body).foregroundColor(.secondary).multilineTextAlignment(.center) }
            if !offer.price.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(offer.price).font(.title.weight(.bold))
                    if !offer.was.isEmpty { Text(offer.was).strikethrough().foregroundColor(.secondary) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(offer.was.isEmpty ? offer.price : "\(offer.price), was \(offer.was)")
            }
            if let error { Text(error).font(.footnote).foregroundColor(.red).multilineTextAlignment(.center) }
            Button(action: redeem) {
                HStack {
                    if busy { ProgressView().tint(theme.onPrimary) }
                    Text(offer.cta).font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
            }
            .disabled(busy)
            .accessibilityIdentifier("snag.offer.redeem")
            Button(declineLabel) { close(.dismissed) }.foregroundColor(.secondary).disabled(busy)
        }
        .padding(22)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 6)
        .accessibilityAddTraits(.isModal)
    }

    private func redeem() {
        busy = true
        error = nil
        Task {
            do {
                if try await core.redeem(offer, appAccountToken: nil) { close(.offerRedeemed) } else { busy = false }
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
}

struct SurveySheet: View {
    let message: SnagInAppMessage
    let close: (InAppOutcome) -> Void
    @State private var picked: Int?
    @State private var comment = ""
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    private var survey: SnagInAppMessage.Survey {
        message.survey ?? .init(kind: .nps, question: message.title, options: [], lowLabel: "Not likely", highLabel: "Very likely")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Text(survey.question).font(.headline)
                Spacer()
                CloseButton { close(.dismissed) }
            }
            if !message.body.isEmpty, message.body != survey.question { Text(message.body).font(.subheadline).foregroundColor(.secondary) }
            switch survey.kind {
            case .nps: npsScale
            case .rating: stars
            case .choice: choices
            }
            if picked != nil {
                TextField("Anything else? (optional)", text: $comment)
                    .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
                Button(action: submit) {
                    Text("Send").font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 13)
                        .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
                }
                .accessibilityIdentifier("snag.survey.submit")
            }
        }
        .padding(20)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 6)
        .accessibilityAddTraits(.isModal)
    }

    private var npsScale: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(0...10, id: \.self) { n in
                    Button { picked = n } label: {
                        Text("\(n)").font(.footnote.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 34)
                            .foregroundColor(picked == n ? theme.onPrimary : .primary)
                            .background(RoundedRectangle(cornerRadius: 7).fill(picked == n ? primary : Color(.secondarySystemBackground)))
                    }
                    .accessibilityLabel("\(n) out of 10")
                }
            }
            HStack { Text(survey.lowLabel); Spacer(); Text(survey.highLabel) }.font(.caption2).foregroundColor(.secondary)
        }
    }

    private var stars: some View {
        HStack(spacing: 12) {
            ForEach(1...5, id: \.self) { n in
                Button { picked = n } label: {
                    Image(systemName: n <= (picked ?? 0) ? "star.fill" : "star").font(.title2).foregroundColor(primary)
                }
                .accessibilityLabel("\(n) star\(n == 1 ? "" : "s")")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var choices: some View {
        VStack(spacing: 8) {
            ForEach(Array(survey.options.enumerated()), id: \.offset) { i, o in
                Button { picked = i } label: {
                    HStack {
                        Text(o).foregroundColor(.primary)
                        Spacer()
                        Image(systemName: picked == i ? "largecircle.fill.circle" : "circle").foregroundColor(picked == i ? primary : .secondary)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
                }
            }
        }
    }

    private func submit() {
        guard let i = picked else { return }
        let value = survey.kind == .choice && survey.options.indices.contains(i) ? survey.options[i] : String(i)
        close(.answered(index: i, value: value, comment: comment.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}
#endif
