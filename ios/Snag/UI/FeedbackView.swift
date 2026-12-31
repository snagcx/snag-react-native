#if canImport(UIKit)
import SwiftUI
import UIKit

extension Snag {
    /// Presents the Feedback screen: "Suggest a feature" and "Report a problem", the ideas users vote on and the
    /// known issues. Does nothing but log when feedback is off for the app (dashboard: Feedback).
    @MainActor
    public static func presentFeedback(from presenter: UIViewController? = nil) {
        guard let core = requireCore() else { return }
        if core.feedbackEnabled.get() == true {
            showFeedback(board: nil, from: presenter)
            return
        }
        // Not known to be on: ask before showing anything.
        Task { @MainActor in
            do {
                let g = core.api.generation
                let board = try await core.engagement.feedbackBoard(generation: g)
                core.feedbackEnabled.set(board.enabled)
                guard board.enabled else {
                    Log.warning("Feedback is off for this app, so there's nothing to present")
                    return
                }
                showFeedback(board: core.api.generation == g ? board : nil, from: presenter)
            } catch {
                Log.warning("Couldn't load feedback, so it wasn't presented:", error: error)
            }
        }
    }

    @MainActor
    private static func showFeedback(board: FeedbackBoard?, from presenter: UIViewController?) {
        guard let host = presenter ?? topViewController() else { Log.error("No view controller to present feedback from"); return }
        if host is UIHostingController<SnagFeedbackView> { return } // already showing
        let vc = UIHostingController(rootView: SnagFeedbackView(board: board))
        vc.modalPresentationStyle = .pageSheet
        host.present(vc, animated: true)
    }
}

/// The Feedback screen as a SwiftUI view, for your own sheet. ``Snag/presentFeedback(from:)`` presents it for you.
///
/// ```swift
/// .sheet(isPresented: $showFeedback) { SnagFeedbackView() }
/// ```
public struct SnagFeedbackView: View {
    private let board: FeedbackBoard?
    @Environment(\.dismiss) private var dismiss

    public init() { board = nil }
    init(board: FeedbackBoard?) { self.board = board }

    public var body: some View {
        if let core = Snag.current {
            let settings = core.remoteSettings.get()
            let theme = Snag.theme
            NavigationView {
                FeedbackContent(model: FeedbackModel(core: core, board: board))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                        }
                    }
            }
            .navigationViewStyle(.stack)
            .environment(\.snagPrimary, theme.resolvedPrimary(settings))
            .environment(\.snagTheme, theme)
            .tint(theme.resolvedPrimary(settings))
            .preferredColorScheme(theme.resolvedScheme(settings))
        } else {
            Text("Call Snag.configure(appKey:) before showing feedback.").padding()
        }
    }
}

/// "Feedback" on the messenger home. The caller shows it only when the board is on.
struct FeedbackEntry: View {
    let core: SnagCore
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        NavigationLink { FeedbackContent(model: FeedbackModel(core: core)) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Feedback").font(.body.weight(.semibold)).foregroundColor(.primary)
                    Text("Suggest a feature or report a problem").font(.footnote).foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "lightbulb.fill").foregroundColor(primary).accessibilityHidden(true)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("snag.feedback")
    }

    /// Whether feedback is on, asked once per configured SDK and remembered (never at SDK start).
    static func isOn(_ core: SnagCore) async -> Bool {
        if let known = core.feedbackEnabled.get() { return known }
        guard let board = try? await core.engagement.feedbackBoard() else { return false }
        core.feedbackEnabled.set(board.enabled)
        return board.enabled
    }
}

/// The screen itself, without a navigation bar of its own (pushed in the messenger, or the root of the sheet).
struct FeedbackContent: View {
    @StateObject private var model: FeedbackModel
    @State private var form: FormKind?
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    enum FormKind: String, Identifiable { case suggest, report; var id: String { rawValue } }

    init(model: @autoclosure @escaping () -> FeedbackModel) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        Group {
            switch model.state {
            case .loaded: board
            case .off: message(icon: "lightbulb", title: "Feedback isn’t available", body: "Check back later.")
            case .failed:
                VStack(spacing: 16) {
                    message(icon: "wifi.exclamationmark", title: "Couldn’t load feedback", body: "Check your connection and try again.")
                    Button("Try again") { Task { await model.load() } }
                        .font(.body.weight(.semibold))
                        .padding(.bottom, 40)
                }
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Feedback")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        .sheet(item: $form) { kind in
            Group {
                switch kind {
                case .suggest: SuggestIdeaForm(model: model)
                case .report: ReportProblemForm(model: model)
                }
            }
            .environment(\.snagPrimary, primary)
            .environment(\.snagTheme, theme)
            .tint(primary)
        }
    }

    private func message(icon: String, title: String, body: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: icon).font(.system(size: 44)).foregroundColor(.secondary).accessibilityHidden(true)
            Text(title).font(.title3.weight(.bold)).multilineTextAlignment(.center)
            Text(body).foregroundColor(.secondary).multilineTextAlignment(.center)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private var board: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                choices
                Picker("Show", selection: $model.tab) {
                    Text("Ideas").tag(FeedbackModel.Tab.ideas)
                    Text("Problems").tag(FeedbackModel.Tab.problems)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("snag.feedback.tabs")
                if let e = model.voteError {
                    Label(e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundColor(.red)
                }
                switch model.tab {
                case .ideas: ideasTab
                case .problems: problemsTab
                }
            }
            .padding(20)
        }
        .refreshable { await model.load() }
    }

    // MARK: The two choices

    private var choices: some View {
        let buttons = Group {
            choice("Suggest a feature", "Others can vote on it", icon: "lightbulb.fill", id: "snag.feedback.suggest") { form = .suggest }
            choice("Report a problem", "Private, we reply to you", icon: "exclamationmark.bubble.fill", id: "snag.feedback.report") { form = .report }
        }
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 12) { buttons }
            } else {
                HStack(alignment: .top, spacing: 12) { buttons }
            }
        }
    }

    private func choice(_ title: String, _ subtitle: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.title2).foregroundColor(primary).accessibilityHidden(true)
                Text(title).font(.body.weight(.semibold)).foregroundColor(.primary)
                Text(subtitle).font(.footnote).foregroundColor(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    // MARK: Ideas

    @ViewBuilder
    private var ideasTab: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary).accessibilityHidden(true)
            TextField("Search ideas", text: $model.search)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .accessibilityIdentifier("snag.feedback.search")
            if !model.search.isEmpty {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FeedbackFilter.allCases) { f in chip(f) }
            }
        }

        let rows = model.visibleIdeas
        if rows.isEmpty {
            Text(model.ideas.isEmpty ? "No ideas yet. Suggest the first one." : "No ideas match.")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else {
            ForEach(rows) { idea in
                ideaRow(idea)
                if idea.id != rows.last?.id { Divider() }
            }
        }
    }

    private func chip(_ f: FeedbackFilter) -> some View {
        let on = model.filter == f
        return Button { model.filter = f } label: {
            Text(f.title).font(.subheadline.weight(on ? .semibold : .regular))
                .foregroundColor(on ? theme.onPrimary : .primary)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(on ? primary : Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("snag.feedback.filter.\(f.rawValue)")
    }

    private func ideaRow(_ idea: FeedbackItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VoteButton(item: idea, showCount: model.showVotes && idea.votes != nil) { Task { await model.toggleVote(idea.id) } }
            VStack(alignment: .leading, spacing: 6) {
                Text(idea.title).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if !idea.body.isEmpty {
                    Text(idea.body).font(.footnote).foregroundColor(.secondary).lineLimit(3)
                }
                if idea.isPending {
                    StatusTag(text: "Waiting for review")
                    Text("Only you can see this").font(.footnote).foregroundColor(.secondary)
                } else {
                    if let tag = FeedbackText.ideaStatus(idea.status) { StatusTag(text: tag, highlighted: true) }
                    if !idea.note.isEmpty { Text(idea.note).font(.footnote).foregroundColor(.secondary) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    // MARK: Problems

    @ViewBuilder
    private var problemsTab: some View {
        if model.issues.isEmpty {
            Text("No known issues right now.")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else {
            ForEach(model.issues) { issue in issueRow(issue) }
        }
        Button { form = .report } label: {
            Text("Report a problem").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("snag.feedback.report-button")
    }

    private func issueRow(_ issue: FeedbackItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(issue.title).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if let tag = FeedbackText.issueStatus(issue.status) { StatusTag(text: tag, highlighted: true) }
            if !issue.note.isEmpty { Text(issue.note).font(.footnote).foregroundColor(.secondary) }
            if let n = issue.votes { Text(FeedbackText.affected(n)).font(.footnote).foregroundColor(.secondary) }
            Button { Task { await model.toggleVote(issue.id) } } label: {
                Label("I have this too", systemImage: issue.voted ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .foregroundColor(issue.voted ? theme.onPrimary : primary)
                    .background(Capsule().fill(issue.voted ? primary : primary.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("I have this too: \(issue.title)")
            .accessibilityValue(issue.voted ? "On" : "Off")
            .accessibilityAddTraits(issue.voted ? .isSelected : [])
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
    }
}

/// The strings beside a row. Unknown statuses are shown as the server named them.
enum FeedbackText {
    static func ideaStatus(_ status: String) -> String? {
        switch status {
        case "", "open": return nil
        case "pending": return "Waiting for review"
        case "planned": return "Planned"
        case "in_progress": return "In progress"
        case "shipped": return "Shipped"
        default: return readable(status)
        }
    }

    static func issueStatus(_ status: String) -> String? {
        switch status {
        case "": return nil
        case "investigating": return "Investigating"
        case "fix_coming": return "Fix coming"
        case "fixed": return "Fixed"
        default: return readable(status)
        }
    }

    static func affected(_ n: Int) -> String { n == 1 ? "1 person affected" : "\(n) people affected" }

    private static func readable(_ status: String) -> String {
        let s = status.replacingOccurrences(of: "_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

private struct StatusTag: View {
    let text: String
    var highlighted = false
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        Text(text).font(.caption.weight(.semibold))
            .foregroundColor(highlighted ? primary : .secondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(highlighted ? primary.opacity(0.12) : Color(.tertiarySystemFill)))
    }
}

/// The up-arrow with the vote count under it.
private struct VoteButton: View {
    let item: FeedbackItem
    let showCount: Bool
    let action: () -> Void
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: "chevron.up").font(.subheadline.weight(.bold))
                if showCount, let n = item.votes { Text("\(n)").font(.subheadline.weight(.semibold)).lineLimit(1) }
            }
            .foregroundColor(item.voted ? theme.onPrimary : .primary)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(minWidth: 48, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 12).fill(item.voted ? primary : Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.voted ? "Remove your vote from \(item.title)" : "Vote for \(item.title)")
        .accessibilityValue(showCount ? (item.votes == 1 ? "1 vote" : "\(item.votes ?? 0) votes") : "")
        .accessibilityAddTraits(item.voted ? .isSelected : [])
        .accessibilityIdentifier("snag.feedback.vote.\(item.id)")
    }
}

// MARK: Suggest a feature

struct SuggestIdeaForm: View {
    @ObservedObject var model: FeedbackModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        NavigationView {
            Group {
                if let sent = model.ideaSent { SentView(text: sent) { dismiss() } } else { form }
            }
            .navigationTitle("Suggest a feature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.ideaSent == nil { Button("Cancel") { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.ideaSent == nil {
                        if model.sendingIdea { ProgressView() } else {
                            Button("Send") { Task { await model.sendIdea() } }
                                .disabled(!model.canSendIdea)
                                .accessibilityIdentifier("snag.feedback.idea.send")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onDisappear { model.resetIdeaForm() }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Title", text: $model.ideaTitle)
                    .accessibilityIdentifier("snag.feedback.idea.title")
            } footer: {
                if model.ideaTitle.count > FeedbackModel.titleLength.upperBound {
                    Text("Keep the title under \(FeedbackModel.titleLength.upperBound) characters.").foregroundColor(.red)
                }
            }
            let similar = model.suggestions
            if !similar.isEmpty {
                Section {
                    ForEach(similar) { idea in
                        Button { Task { await model.setVote(idea.id, to: true) } } label: {
                            HStack {
                                Text(idea.title).foregroundColor(.primary).multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                if idea.voted {
                                    Label("Voted", systemImage: "checkmark").font(.footnote.weight(.semibold)).foregroundColor(primary)
                                } else {
                                    Text("Vote").font(.footnote.weight(.semibold)).foregroundColor(primary)
                                }
                            }
                        }
                        .disabled(idea.voted)
                        .accessibilityLabel(idea.voted ? "Voted for \(idea.title)" : "Vote for \(idea.title)")
                    }
                } header: {
                    Text("Already requested? Vote instead")
                }
            }
            Section {
                PlaceholderEditor(text: $model.ideaDetails, placeholder: "Details (optional)")
                    .accessibilityIdentifier("snag.feedback.idea.details")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if model.ideaDetails.count > FeedbackModel.detailsLimit {
                        Text("Keep the details under \(FeedbackModel.detailsLimit) characters.").foregroundColor(.red)
                    }
                    if let e = model.ideaError { Text(e).foregroundColor(.red) }
                    if let e = model.voteError { Text(e).foregroundColor(.red) }
                }
            }
        }
    }
}

// MARK: Report a problem

struct ReportProblemForm: View {
    @ObservedObject var model: FeedbackModel
    @State private var showPicker = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if let sent = model.problemSent { SentView(text: sent) { dismiss() } } else { form }
            }
            .navigationTitle("Report a problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.problemSent == nil { Button("Cancel") { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.problemSent == nil {
                        if model.sendingProblem { ProgressView() } else {
                            Button("Send") { Task { await model.sendProblem() } }
                                .disabled(!model.canSendProblem)
                                .accessibilityIdentifier("snag.feedback.problem.send")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showPicker) { PhotoPicker { model.screenshot = $0 } }
        .onDisappear { model.resetProblemForm() }
    }

    private var form: some View {
        Form {
            Section {
                PlaceholderEditor(text: $model.problemText, placeholder: "What went wrong?")
                    .accessibilityIdentifier("snag.feedback.problem.text")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if model.problemText.count > FeedbackModel.problemLength.upperBound {
                        Text("Keep it under \(FeedbackModel.problemLength.upperBound) characters.").foregroundColor(.red)
                    }
                    if let e = model.problemError { Text(e).foregroundColor(.red) }
                }
            }
            Section {
                if let shot = model.screenshot {
                    HStack(spacing: 12) {
                        if let img = UIImage(data: shot.data) {
                            Image(uiImage: img).resizable().scaledToFill().frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
                        }
                        Text("Screenshot added")
                        Spacer()
                        Button { model.screenshot = nil } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove screenshot")
                    }
                } else {
                    Button { showPicker = true } label: { Label("Add a screenshot (optional)", systemImage: "photo") }
                        .accessibilityIdentifier("snag.feedback.problem.screenshot")
                }
            }
            Section {
                detail("App version", model.context.appVersion)
                detail("OS", model.context.os)
                detail("Device", model.context.device)
                if let screen = model.context.screen, !screen.isEmpty { detail("Screen", screen) }
            } header: {
                Text("Sent with your report")
            }
        }
    }

    @ViewBuilder
    private func detail(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                Spacer(minLength: 12)
                Text(value).multilineTextAlignment(.trailing)
            }
            .font(.footnote)
            .foregroundColor(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The confirmation a form turns into once it was sent.
private struct SentView: View {
    let text: String
    let done: () -> Void
    @Environment(\.snagPrimary) private var primary

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundColor(primary).accessibilityHidden(true)
            Text(text).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            Button("Done", action: done).font(.body.weight(.semibold))
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .onAppear { UIAccessibility.post(notification: .announcement, argument: text) }
    }
}

/// A multi-line text field with a placeholder (iOS 15 has no `TextField(axis:)`).
private struct PlaceholderEditor: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder).foregroundColor(Color(.placeholderText))
                    .padding(.top, 8).padding(.leading, 5)
                    .accessibilityHidden(true)
            }
            TextEditor(text: $text)
                .frame(minHeight: 110)
                .accessibilityLabel(placeholder)
        }
    }
}
#endif
