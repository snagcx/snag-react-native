#if canImport(UIKit)
import SwiftUI

/// The Snag messenger: a home screen with the user's conversations and a thread view.
/// Present it with `Snag.presentMessenger()` (UIKit) or `.snagMessenger(isPresented:)` (SwiftUI),
/// or embed `SnagMessengerView()` yourself.
public struct SnagMessengerView: View {
    private let initialConversationId: String?
    private let startNew: Bool
    @Environment(\.dismiss) private var dismiss

    /// - Parameters:
    ///   - conversationId: open this thread directly (e.g. from a push).
    ///   - startNewConversation: open straight into a new message.
    public init(conversationId: String? = nil, startNewConversation: Bool = false) {
        initialConversationId = conversationId
        startNew = startNewConversation
    }

    public var body: some View {
        if let store = MessengerStore.make() {
            MessengerRoot(store: store, initialConversationId: initialConversationId, startNew: startNew, close: { dismiss() })
        } else {
            Text("Call Snag.configure(appKey:) before showing the messenger.").padding()
        }
    }
}

struct MessengerRoot: View {
    @StateObject var store: MessengerStore
    let initialConversationId: String?
    let startNew: Bool
    let close: () -> Void
    @State private var route: Route?

    enum Route: Hashable, Identifiable {
        case conversation(String), new
        var id: String { switch self { case .conversation(let c): return c; case .new: return "new" } }
    }

    init(store: MessengerStore, initialConversationId: String?, startNew: Bool, close: @escaping () -> Void) {
        _store = StateObject(wrappedValue: store)
        self.initialConversationId = initialConversationId
        self.startNew = startNew
        self.close = close
        _route = State(initialValue: initialConversationId.map { .conversation($0) } ?? (startNew ? .new : nil))
    }

    var body: some View {
        let theme = Snag.theme
        NavigationView {
            HomeView(store: store, route: $route, close: close)
                .background(routeLink)
        }
        .navigationViewStyle(.stack)
        .environment(\.snagTheme, theme)
        .environment(\.snagPrimary, theme.resolvedPrimary(store.settings))
        .tint(theme.resolvedPrimary(store.settings))
        .preferredColorScheme(theme.resolvedScheme(store.settings))
        .task { await store.refresh() }
        // A reply push while this messenger is open (presented, `.snagMessenger` sheet or embedded) opens its thread here.
        .onReceive(NotificationCenter.default.publisher(for: MessengerRoot.openConversation)) { n in
            guard let id = n.object as? String else { return }
            route = .conversation(id)
        }
        .onAppear { MessengerRoot.openCount += 1 }
        .onDisappear { MessengerRoot.openCount -= 1 }
    }

    static let openConversation = Notification.Name("cx.snag.messenger.openConversation")
    /// Messengers currently on screen.
    @MainActor static var openCount = 0

    /// iOS 15-compatible programmatic navigation.
    private var routeLink: some View {
        NavigationLink(isActive: Binding(get: { route != nil }, set: { if !$0 { route = nil; Task { await store.refresh() } } })) {
            if let route {
                ConversationView(store: store.conversationStore(for: { if case .conversation(let id) = route { return id }; return nil }()),
                                 messenger: store)
                    .id(route.id)
            }
        } label: { EmptyView() }
        .hidden()
    }
}

struct HomeView: View {
    @ObservedObject var store: MessengerStore
    @Binding var route: MessengerRoot.Route?
    let close: () -> Void
    @State private var feedbackOn = Snag.current?.feedbackEnabled.get() ?? false
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                Button { route = .new } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Send us a message").font(.body.weight(.semibold))
                            if let t = store.settings.replyTime, !t.isEmpty {
                                Text("The team \(t)").font(.footnote).foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "paperplane.fill").foregroundColor(primary)
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("snag.new-conversation")

                HelpPreview()

                if feedbackOn, let core = Snag.current { FeedbackEntry(core: core) }

                if !store.conversations.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Your conversations").font(.subheadline.weight(.semibold)).foregroundColor(.secondary)
                            .padding(.bottom, 8)
                        ForEach(store.conversations) { c in
                            Button { route = .conversation(c.id) } label: { ConversationRow(conversation: c) }
                                .buttonStyle(.plain)
                            if c.id != store.conversations.last?.id { Divider().padding(.leading, 52) }
                        }
                    }
                } else if store.isLoading {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 24)
                }
                if let e = store.error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundColor(.secondary)
                }
            }
            .padding(20)
        }
        .refreshable { await store.refresh() }
        // Asked the first time the messenger opens, then remembered: no extra call at SDK start.
        .task { if !feedbackOn, let core = Snag.current { feedbackOn = await FeedbackEntry.isOn(core) } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Text(store.settings.teamName.flatMap { $0.isEmpty ? nil : $0 } ?? "Support").font(.headline) }
            ToolbarItem(placement: .cancellationAction) {
                Button(action: close) { Image(systemName: "xmark") }.accessibilityLabel("Close")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(greetingName).font(.title2.weight(.bold))
            if !subtitle.isEmpty { Text(subtitle).font(.body).foregroundColor(.secondary) }
        }
        .padding(.top, 8)
    }

    private var greetingName: String {
        if let n = store.user?.name?.split(separator: " ").first { return "Hi \(n) 👋" }
        return "Hi there 👋"
    }

    /// The dashboard greeting without its own salutation ("Hi there! How can we help?" → "How can we help?"),
    /// since the title already says hi.
    private var subtitle: String {
        let g = store.settings.greeting ?? "How can we help?"
        let stripped = g.replacingOccurrences(of: #"^\s*(hi|hello|hey)( there)?[!,.]?\s*"#, with: "",
                                              options: [.regularExpression, .caseInsensitive])
        return stripped.isEmpty ? g : stripped
    }
}

/// Search box + popular articles on the messenger home.
struct HelpPreview: View {
    @State private var popular: [SnagArticleSummary] = []
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        if let core = Snag.current {
            VStack(alignment: .leading, spacing: 0) {
                NavigationLink { HelpCenterContent(store: HelpStore(api: core.engagement)) } label: {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                        Text("Search for help").foregroundColor(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                    }
                    .padding(14)
                }
                .accessibilityIdentifier("snag.help.search")
                ForEach(popular.prefix(3)) { a in
                    Divider().padding(.leading, 14)
                    NavigationLink { ArticleView(articleId: a.id) } label: {
                        HStack {
                            Text(a.title).font(.subheadline).foregroundColor(.primary).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                        }
                        .padding(14)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
            .task { if popular.isEmpty { popular = (try? await core.engagement.helpHome().popular) ?? [] } }
        }
    }
}

struct ConversationRow: View {
    let conversation: SnagConversation
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        HStack(spacing: 12) {
            Avatar(name: authorLabel, kind: conversation.lastMessageAuthor)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(conversation.subject.isEmpty ? authorLabel : conversation.subject)
                        .font(.subheadline.weight(conversation.unreadCount > 0 ? .semibold : .regular)).lineLimit(1)
                    Spacer()
                    if let d = conversation.lastMessageAt { Text(d.snagShort).font(.caption).foregroundColor(.secondary) }
                }
                HStack {
                    Text(conversation.lastMessagePreview.snagPlainText).font(.footnote).foregroundColor(.secondary).lineLimit(1)
                    Spacer()
                    if conversation.unreadCount > 0 {
                        Text("\(conversation.unreadCount)").font(.caption2.weight(.bold)).foregroundColor(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(primary))
                    }
                    if conversation.status == .closed { Image(systemName: "checkmark.circle").font(.caption).foregroundColor(.secondary) }
                }
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var authorLabel: String {
        switch conversation.lastMessageAuthor {
        case "user": return "You"
        case "ai": return "AI agent"
        default: return "Support"
        }
    }
}

struct Avatar: View {
    let name: String
    let kind: String
    var url: String? = nil
    var size: CGFloat = 40
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        ZStack {
            Circle().fill(primary.opacity(0.14))
            if kind == "ai" {
                Image(systemName: "sparkles").font(.system(size: size * 0.42)).foregroundColor(primary)
            } else {
                Text(initials).font(.system(size: size * 0.38, weight: .semibold)).foregroundColor(primary)
            }
            if let u = WebLink.url(url) {
                AsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                    .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        let s = parts.compactMap(\.first).map(String.init).joined()
        return s.isEmpty ? "?" : s.uppercased()
    }
}

extension String {
    /// Markdown emphasis/links stripped, for one-line previews.
    var snagPlainText: String {
        replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(\*\*|__|\*|_|`)"#, with: "", options: .regularExpression)
    }
}

extension Date {
    var snagShort: String {
        let cal = Calendar.current
        let f = DateFormatter()
        if cal.isDateInToday(self) { f.timeStyle = .short; f.dateStyle = .none }
        else if let days = cal.dateComponents([.day], from: self, to: Date()).day, days < 7 { f.dateFormat = "EEE" }
        else { f.dateStyle = .short; f.timeStyle = .none }
        return f.string(from: self)
    }
}
#endif
