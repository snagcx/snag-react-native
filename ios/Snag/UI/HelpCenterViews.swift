#if canImport(UIKit)
import SwiftUI

@MainActor
final class HelpStore: ObservableObject {
    @Published var collections: [SnagHelpCollection] = []
    @Published var popular: [SnagArticleSummary] = []
    @Published var results: [SnagArticleSummary]?
    @Published var error: String?
    @Published var query = "" { didSet { scheduleSearch() } }
    let api: EngagementAPI
    private var searchTask: Task<Void, Never>?

    init(api: EngagementAPI) { self.api = api }

    func load() async {
        do {
            let home = try await api.helpHome()
            collections = home.collections.filter { $0.articleCount > 0 }
            popular = home.popular
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = nil; return }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            if let r = try? await api.searchArticles(q), !Task.isCancelled { results = r }
        }
    }
}

/// Searchable help center. Shown inside the messenger, or on its own with `Snag.presentHelpCenter()`.
public struct SnagHelpCenterView: View {
    @Environment(\.dismiss) private var dismiss
    public init() {}
    public var body: some View {
        if let core = Snag.current {
            let settings = core.remoteSettings.get()
            NavigationView {
                HelpCenterContent(store: HelpStore(api: core.engagement), standalone: true)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close") } }
            }
            .navigationViewStyle(.stack)
            .environment(\.snagPrimary, Snag.theme.resolvedPrimary(settings))
            .tint(Snag.theme.resolvedPrimary(settings))
        } else {
            Text("Call Snag.configure(appKey:) first.")
        }
    }
}

struct HelpCenterContent: View {
    @StateObject var store: HelpStore
    var standalone = false
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        List {
            if let results = store.results {
                Section(results.isEmpty ? "No articles match “\(store.query)”" : "Results") {
                    ForEach(results) { a in ArticleLink(summary: a) }
                }
                if results.isEmpty { Section { MessageUsRow() } }
            } else {
                if !store.collections.isEmpty {
                    Section("Topics") {
                        ForEach(store.collections) { c in
                            NavigationLink { CollectionView(collection: c, api: store.api) } label: {
                                HStack {
                                    Image(systemName: "folder").foregroundColor(primary)
                                    Text(c.name)
                                    Spacer()
                                    Text("\(c.articleCount)").foregroundColor(.secondary).font(.footnote)
                                }
                            }
                        }
                    }
                }
                if !store.popular.isEmpty {
                    Section("Popular") { ForEach(store.popular) { a in ArticleLink(summary: a) } }
                }
                if standalone { Section { MessageUsRow() } }
            }
            if let e = store.error { Text(e).font(.footnote).foregroundColor(.secondary) }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $store.query, prompt: "Search for help")
        .navigationTitle("Help")
        .task { await store.load() }
    }
}

struct ArticleLink: View {
    let summary: SnagArticleSummary
    var body: some View {
        NavigationLink { ArticleView(articleId: summary.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title).font(.subheadline.weight(.medium))
                if !summary.excerpt.isEmpty {
                    Text(summary.excerpt.snagPlainText.replacingOccurrences(of: "#", with: "")).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

struct MessageUsRow: View {
    var body: some View {
        Button { Snag.presentMessenger(startNewConversation: true) } label: {
            Label("Still need help? Message us", systemImage: "bubble.left.and.bubble.right")
        }
    }
}

struct CollectionView: View {
    let collection: SnagHelpCollection
    let api: EngagementAPI
    @State private var articles: [SnagArticleSummary] = []
    var body: some View {
        List(articles) { a in ArticleLink(summary: a) }
            .navigationTitle(collection.name)
            .task { articles = (try? await api.articles(inCollection: collection.id)) ?? [] }
    }
}

/// One article, rendered from Markdown, with "Was this helpful?" feedback.
public struct ArticleView: View {
    let articleId: String
    @State private var article: SnagArticle?
    @State private var error: String?
    @State private var voted: Bool?
    @Environment(\.snagPrimary) private var primary

    public init(articleId: String) { self.articleId = articleId }

    public var body: some View {
        ScrollView {
            if let a = article {
                VStack(alignment: .leading, spacing: 14) {
                    Text(a.title).font(.title2.weight(.bold))
                    MarkdownBody(markdown: a.body)
                    Divider().padding(.top, 8)
                    feedback
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let error {
                Text(error).foregroundColor(.secondary).padding(40)
            } else {
                ProgressView().padding(40)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard article == nil, let core = Snag.current else { return }
            do { article = try await core.engagement.article(articleId) } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var feedback: some View {
        if let voted {
            VStack(alignment: .leading, spacing: 8) {
                Text(voted ? "Thanks! Glad it helped." : "Thanks for telling us.").font(.subheadline)
                if !voted { MessageUsRow().font(.subheadline) }
            }
        } else {
            HStack {
                Text("Was this helpful?").font(.subheadline)
                Spacer()
                Button { vote(true) } label: { Label("Yes", systemImage: "hand.thumbsup") }.buttonStyle(.bordered)
                Button { vote(false) } label: { Label("No", systemImage: "hand.thumbsdown") }.buttonStyle(.bordered)
            }
        }
    }

    private func vote(_ helpful: Bool) {
        voted = helpful
        guard let core = Snag.current else { return }
        Task { try? await core.engagement.articleFeedback(articleId, helpful: helpful) }
    }
}

/// Block-level Markdown (headings, lists, paragraphs) with inline styling via AttributedString.
struct MarkdownBody: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .heading(let level, let text):
                    inline(text).font(level <= 1 ? .title3.weight(.bold) : .headline).padding(.top, 4)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•"); inline(text) }
                case .numbered(let n, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) { Text("\(n).").monospacedDigit(); inline(text) }
                case .paragraph(let text):
                    inline(text)
                }
            }
        }
        .font(.body)
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> Text {
        if let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { return Text(a) }
        return Text(s)
    }

    enum Block { case heading(Int, String), bullet(String), numbered(Int, String), paragraph(String) }

    var blocks: [Block] { Self.parse(markdown) }

    static func parse(_ md: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() { if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] } }
        for raw in md.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                let level = line.prefix { $0 == "#" }.count
                out.append(.heading(level, line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush(); out.append(.bullet(String(line.dropFirst(2))))
            } else if let dot = line.firstIndex(of: "."), let n = Int(line[..<dot]), line[line.index(after: dot)...].hasPrefix(" ") {
                flush(); out.append(.numbered(n, line[line.index(dot, offsetBy: 2)...].trimmingCharacters(in: .whitespaces)))
            } else {
                para.append(line)
            }
        }
        flush()
        return out
    }
}
#endif
