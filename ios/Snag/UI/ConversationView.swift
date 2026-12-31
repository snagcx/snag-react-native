#if canImport(UIKit)
import SwiftUI
import PhotosUI

struct ConversationView: View {
    @StateObject var store: ConversationStore
    @ObservedObject var messenger: MessengerStore
    @Environment(\.snagPrimary) private var primary
    @State private var showPicker = false
    @State private var attachment: DraftAttachment?
    @State private var emailPrompt = ""
    @FocusState private var composerFocused: Bool
    /// The oldest message on screen before a page of older ones loads, to scroll back to it.
    @State private var oldestShown: String?

    init(store: ConversationStore, messenger: MessengerStore) {
        _store = StateObject(wrappedValue: store)
        self.messenger = messenger
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if store.hasMore {
                            // Keyed by the oldest message, so it loads the next page each time it's reached.
                            ProgressView().padding(8).task(id: store.items.first?.id) { await store.loadOlder() }
                        }
                        if store.isNew && store.items.isEmpty { intro }
                        ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                            row(item, previous: index > 0 ? store.items[index - 1] : nil)
                                .id(item.id)
                        }
                        if let name = store.agentTyping {
                            TypingIndicator(name: name).frame(maxWidth: .infinity, alignment: .leading).id("typing")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                // Only when the newest item changes (a new message), not when older ones are added at the top:
                // then the reader stays on the message they were looking at.
                .onChange(of: store.items.last?.id) { _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: store.items.first?.id) { newFirst in
                    if let old = oldestShown, old != newFirst, store.items.contains(where: { $0.id == old }) {
                        proxy.scrollTo(old, anchor: .top)
                    }
                    oldestShown = newFirst
                }
                .onChange(of: store.agentTyping) { _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onAppear { oldestShown = store.items.first?.id; proxy.scrollTo("bottom", anchor: .bottom) }
                .onTapGesture { composerFocused = false }
            }
            if let e = store.error, store.items.isEmpty {
                Text(e).font(.footnote).foregroundColor(.secondary).padding()
            }
            if !messenger.isConnected {
                Text("Connecting…").font(.caption2).foregroundColor(.secondary).padding(.bottom, 2)
            }
            if needsEmail { emailGate } else { composer }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(title).font(.headline).lineLimit(1)
                    if let t = messenger.settings.replyTime, !t.isEmpty, store.conversation?.status != .closed {
                        Text("The team \(t)").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        }
        .task { await store.load() }
        .onAppear { store.setVisible(true) }
        .onDisappear { store.setVisible(false) }
        .sheet(isPresented: $showPicker) {
            PhotoPicker { picked in attachment = picked }
        }
    }

    private var title: String {
        if let s = store.conversation?.subject, !s.isEmpty { return s }
        return messenger.settings.teamName.flatMap { $0.isEmpty ? nil : $0 } ?? "Support"
    }

    private var needsEmail: Bool {
        messenger.settings.requireEmailForAnonymous && (messenger.user?.anonymous ?? true) && messenger.user?.email == nil && store.isNew
    }

    private var intro: some View {
        VStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 32)).foregroundColor(primary)
            Text(messenger.settings.greeting ?? "How can we help?").font(.subheadline).multilineTextAlignment(.center)
            if let t = messenger.settings.replyTime, !t.isEmpty { Text("The team \(t)").font(.caption).foregroundColor(.secondary) }
        }
        .padding(.vertical, 40)
    }

    @ViewBuilder
    private func row(_ item: ChatItem, previous: ChatItem?) -> some View {
        switch item {
        case .message(let m):
            switch m.kind {
            case .event:
                Text(m.body).font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            case .csatRequest:
                CSATCard(rated: store.conversation?.csatRating) { rating in Task { await store.rate(rating) } }
            case .offer:
                if case .object(let o)? = m.payload["offer"], let core = Snag.current {
                    ChatOfferCard(offer: SnagOffer(o), core: core)
                }
            case .card where m.payload["card"]?.stringValue == "paywall":
                ChatPaywallCard(title: m.body, placement: m.payload["placement"]?.stringValue)
            default:
                MessageBubble(message: m, showAuthor: showAuthor(m, previous: previous),
                              read: m.isFromUser && isLastUserMessage(m) && (m.readByAgentAt != nil || (store.readByAgentAt ?? .distantPast) >= m.createdAt))
            }
        case .pending(let p):
            PendingBubble(pending: p, retry: { store.retry(p.id) }, discard: { store.discard(p.id) })
        }
    }

    private func showAuthor(_ m: SnagMessage, previous: ChatItem?) -> Bool {
        guard !m.isFromUser else { return false }
        if case .message(let prev)? = previous, prev.author.type == m.author.type, prev.author.id == m.author.id,
           m.createdAt.timeIntervalSince(prev.createdAt) < 300 { return false }
        return true
    }

    private func isLastUserMessage(_ m: SnagMessage) -> Bool {
        for item in store.items.reversed() {
            if case .message(let x) = item, x.isFromUser { return x.id == m.id }
        }
        return false
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let a = attachment {
                HStack(spacing: 8) {
                    if a.mimeType.hasPrefix("image/"), let img = UIImage(data: a.data) {
                        Image(uiImage: img).resizable().scaledToFill().frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        Image(systemName: "doc").frame(width: 44, height: 44)
                    }
                    Text(a.filename).font(.caption).lineLimit(1)
                    Spacer()
                    Button { attachment = nil } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                        .accessibilityLabel("Remove attachment")
                }
                .padding(.horizontal, 12)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { showPicker = true } label: {
                    Image(systemName: "photo").font(.system(size: 20)).foregroundColor(.secondary).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Attach a photo")
                composerField
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                        .foregroundColor(canSend ? primary : Color(.tertiaryLabel))
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("snag.send")
            }
            .padding(.horizontal, 10)
        }
        .padding(.vertical, 8)
        .background(Color(.systemBackground).shadow(color: .black.opacity(0.06), radius: 3, y: -1))
    }

    @ViewBuilder
    private var composerField: some View {
        let field: some View = Group {
            if #available(iOS 16, *) {
                TextField("Message", text: $store.draft, axis: .vertical).lineLimit(1...5)
            } else {
                TextField("Message", text: $store.draft)
            }
        }
        field
            .focused($composerFocused)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 20).fill(Color(.secondarySystemBackground)))
            .accessibilityIdentifier("snag.composer")
            .submitLabel(.send)
            .onSubmit(send)
    }

    private var canSend: Bool { !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachment != nil }

    private func send() {
        guard canSend else { return }
        store.send(attachment: attachment)
        attachment = nil
    }

    private var emailGate: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Get notified by email when we reply").font(.footnote.weight(.semibold))
            HStack {
                TextField("you@example.com", text: $emailPrompt)
                    .keyboardType(.emailAddress).textContentType(.emailAddress).autocapitalization(.none)
                    .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
                Button("Continue") {
                    let email = emailPrompt.trimmingCharacters(in: .whitespaces)
                    Snag.setTraits(SnagTraits(email: email)) { _ in Task { await messenger.refresh() } }
                }
                .disabled(!emailPrompt.contains("@"))
            }
        }
        .padding(12)
    }
}

struct MessageBubble: View {
    let message: SnagMessage
    let showAuthor: Bool
    let read: Bool
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    var body: some View {
        let mine = message.isFromUser
        HStack(alignment: .bottom, spacing: 8) {
            if mine { Spacer(minLength: 48) }
            if !mine {
                if showAuthor { Avatar(name: message.author.name, kind: message.author.type.rawValue, url: message.author.avatarUrl, size: 28) }
                else { Color.clear.frame(width: 28, height: 1) }
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if showAuthor {
                    Text(authorName).font(.caption2).foregroundColor(.secondary).padding(.horizontal, 4)
                }
                ForEach(message.attachments) { a in AttachmentView(attachment: a) }
                if !message.body.isEmpty {
                    Text(WebLink.markdown(message.body)) // markdown links render as links (web addresses only)
                        .font(.body)
                        .foregroundColor(mine ? theme.onPrimary : .primary)
                        .tint(mine ? theme.onPrimary : primary)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: theme.cornerRadius, style: .continuous)
                            .fill(mine ? primary : Color(.secondarySystemBackground)))
                        .textSelection(.enabled)
                }
                if !message.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sources").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                        ForEach(message.sources, id: \.id) { s in
                            NavigationLink { ArticleView(articleId: s.id) } label: {
                                Label(s.title, systemImage: "doc.text").font(.caption).foregroundColor(primary).lineLimit(1)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }
                HStack(spacing: 4) {
                    Text(message.createdAt.snagShort)
                    if read { Text("· Seen") }
                }
                .font(.caption2).foregroundColor(.secondary).padding(.horizontal, 4)
            }
            if !mine { Spacer(minLength: 48) }
        }
        .accessibilityElement(children: .combine)
    }

    private var authorName: String {
        switch message.author.type {
        case .ai: return message.author.name.isEmpty ? "AI agent" : message.author.name
        case .bot: return "Bot"
        default: return message.author.name.isEmpty ? "Support" : message.author.name
        }
    }
}

struct PendingBubble: View {
    let pending: PendingMessage
    let retry: () -> Void
    let discard: () -> Void
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 3) {
                if let d = pending.imageData, let img = UIImage(data: d) {
                    Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 14)).opacity(0.7)
                } else if let f = pending.fileName {
                    Label(f, systemImage: "doc").font(.caption)
                }
                if !pending.body.isEmpty {
                    Text(pending.body).foregroundColor(theme.onPrimary)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: theme.cornerRadius, style: .continuous).fill(primary.opacity(0.6)))
                }
                switch pending.state {
                case .sending:
                    Text("Sending…").font(.caption2).foregroundColor(.secondary)
                case .failed:
                    HStack(spacing: 10) {
                        Label("Not sent", systemImage: "exclamationmark.circle").foregroundColor(.red)
                        Button("Retry", action: retry)
                        Button("Delete", role: .destructive, action: discard)
                    }
                    .font(.caption2)
                }
            }
        }
    }
}

struct AttachmentView: View {
    let attachment: SnagAttachment
    @Environment(\.openURL) private var openURL

    var body: some View {
        if attachment.isImage, let url = attachment.url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let img): img.resizable().scaledToFit()
                case .failure: Image(systemName: "photo").frame(width: 120, height: 90)
                default: ProgressView().frame(width: 120, height: 90)
                }
            }
            .frame(maxWidth: 220, maxHeight: 260)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture { openURL(url) }
            .accessibilityLabel("Image \(attachment.filename)")
        } else {
            Button { if let u = attachment.url { openURL(u) } } label: {
                Label("\(attachment.filename) · \(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))",
                      systemImage: "doc")
                    .font(.caption).padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)
        }
    }
}

struct CSATCard: View {
    let rated: Int?
    let rate: (Int) -> Void
    @State private var picked: Int?
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        let value = picked ?? rated
        VStack(spacing: 8) {
            Text(value == nil ? "How did we do?" : "Thanks for your feedback").font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                ForEach(1...5, id: \.self) { i in
                    Button { guard value == nil else { return }; picked = i; rate(i) } label: {
                        Image(systemName: i <= (value ?? 0) ? "star.fill" : "star").font(.title3).foregroundColor(primary)
                    }
                    .accessibilityLabel("\(i) star\(i == 1 ? "" : "s")")
                    .disabled(value != nil)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
        .padding(.vertical, 6)
    }
}

struct TypingIndicator: View {
    let name: String
    @State private var phase = 0.0

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(Color.secondary).frame(width: 6, height: 6)
                        .opacity(0.35 + 0.65 * max(0, sin(phase + Double(i) * 0.9)))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
            if !name.isEmpty { Text("\(name) is typing").font(.caption2).foregroundColor(.secondary) }
        }
        .padding(.leading, 36)
        .onAppear { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = .pi * 2 } }
        .accessibilityLabel(name.isEmpty ? "Typing" : "\(name) is typing")
    }
}

/// PHPicker wrapper (iOS 14+; no photo-library permission needed).
struct PhotoPicker: UIViewControllerRepresentable {
    let onPick: @MainActor @Sendable (DraftAttachment) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoPicker
        init(_ p: PhotoPicker) { parent = p }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.dismiss()
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
            let onPick = parent.onPick
            provider.loadObject(ofClass: UIImage.self) { obj, _ in
                guard let img = obj as? UIImage, let data = img.snagJPEG() else { return }
                let picked = DraftAttachment(data: data, filename: "photo-\(Int(Date().timeIntervalSince1970)).jpg", mimeType: "image/jpeg")
                Task { @MainActor in onPick(picked) }
            }
        }
    }
}

extension UIImage {
    /// Downscale to ≤2048 px on the long side and JPEG-encode (keeps uploads well under the 20 MB limit).
    func snagJPEG(maxSide: CGFloat = 2048, quality: CGFloat = 0.8) -> Data? {
        let scale = min(1, maxSide / max(size.width, size.height))
        guard scale < 1 else { return jpegData(compressionQuality: quality) }
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let img = UIGraphicsImageRenderer(size: target).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
        return img.jpegData(compressionQuality: quality)
    }
}
#endif

#if canImport(UIKit)
/// A retention offer sent by the team in chat, redeemable in place.
struct ChatOfferCard: View {
    let offer: SnagOffer
    let core: SnagCore
    @State private var state: Stage = .idle
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    enum Stage: Equatable { case idle, buying, done, failed(String) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Offer for you", systemImage: "gift.fill").font(.caption.weight(.semibold)).foregroundColor(primary)
            Text(offer.title.isEmpty ? "A special offer" : offer.title).font(.headline)
            if !offer.body.isEmpty { Text(offer.body).font(.subheadline).foregroundColor(.secondary) }
            if !offer.price.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(offer.price).font(.title3.weight(.bold))
                    if !offer.was.isEmpty { Text(offer.was).strikethrough().foregroundColor(.secondary) }
                }
            }
            switch state {
            case .done:
                Label("Redeemed. Thank you!", systemImage: "checkmark.circle.fill").foregroundColor(.green).font(.subheadline.weight(.semibold))
            default:
                Button(action: redeem) {
                    HStack { if state == .buying { ProgressView().tint(theme.onPrimary) }; Text(offer.cta).font(.body.weight(.semibold)) }
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 11).fill(primary))
                }
                .disabled(state == .buying)
                if case .failed(let e) = state { Text(e).font(.caption).foregroundColor(.red) }
            }
        }
        .padding(14)
        .frame(maxWidth: 300, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 36)
    }

    private func redeem() {
        state = .buying
        Task {
            do { state = try await core.redeem(offer, appAccountToken: nil) ? .done : .idle }
            catch { state = .failed(error.localizedDescription) }
        }
    }
}

/// A "see plans" card that opens the app's paywall (via Snag.onPaywallRequested).
struct ChatPaywallCard: View {
    let title: String
    let placement: String?
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    var body: some View {
        Button {
            if let h = Snag.onPaywallRequested { h(placement) } else { Log.warning("Paywall card tapped but Snag.onPaywallRequested isn't set") }
        } label: {
            Label(title.isEmpty ? "See plans" : title, systemImage: "sparkles").font(.body.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 11)
                .foregroundColor(theme.onPrimary).background(Capsule().fill(primary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 36)
    }
}
#endif
