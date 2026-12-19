#if canImport(UIKit)
import SwiftUI
import UIKit

extension SnagReferrals {
    /// Presents the referral sheet: the user's link and code with Share and Copy, both rewards, invite counts,
    /// a "Have an invite code?" field and the user's rewards.
    @MainActor
    public func presentSheet(from presenter: UIViewController? = nil) {
        guard Snag.isConfigured else { Log.error(SnagError.notConfigured.localizedDescription); return }
        guard let host = presenter ?? Snag.topViewController() else { Log.error("No view controller to present the referral sheet from"); return }
        if host is UIHostingController<SnagReferralView> { return } // already showing
        let vc = UIHostingController(rootView: SnagReferralView())
        vc.modalPresentationStyle = .pageSheet
        host.present(vc, animated: true)
    }
}

/// The referral screen as a SwiftUI view, for your own sheet or navigation stack. ``SnagReferrals/presentSheet(from:)``
/// presents it for you.
///
/// ```swift
/// .sheet(isPresented: $showInvites) { SnagReferralView() }
/// ```
public struct SnagReferralView: View {
    public init() {}

    public var body: some View {
        if let core = Snag.current {
            let settings = core.remoteSettings.get()
            let theme = Snag.theme
            ReferralScreen(core: core)
                .environment(\.snagPrimary, theme.resolvedPrimary(settings))
                .environment(\.snagTheme, theme)
                .tint(theme.resolvedPrimary(settings))
                .preferredColorScheme(theme.resolvedScheme(settings))
        } else {
            Text("Call Snag.configure(appKey:) before showing invites.").padding()
        }
    }
}

struct ReferralScreen: View {
    let core: SnagCore
    @State private var info: SnagReferralInfo?
    @State private var loadFailed = false
    @State private var code = ""
    @State private var claiming = false
    @State private var claimError: String?
    @State private var claimed: String?
    @State private var copied = false
    @State private var redeeming: String?
    @State private var rewardError: String?
    @State private var reportedShown = Set<String>()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.snagPrimary) private var primary
    @Environment(\.snagTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationView {
            Group {
                if let info, info.enabled { program(info) }
                else if info != nil { off }
                else if loadFailed { failed }
                else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .navigationTitle("Invite friends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
            }
        }
        .navigationViewStyle(.stack)
        .task { await load() }
    }

    // MARK: States

    private var off: some View {
        message(icon: "gift", title: "Invites aren’t available", body: "Check back later.")
    }

    private var failed: some View {
        VStack(spacing: 16) {
            message(icon: "wifi.exclamationmark", title: "Couldn’t load your invite link", body: "Check your connection and try again.")
            Button("Try again") { loadFailed = false; Task { await load() } }
                .font(.body.weight(.semibold))
                .padding(.bottom, 40)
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

    private func program(_ info: SnagReferralInfo) -> some View {
        List {
            Section { header(info) }.listRowBackground(Color.clear)
            Section { link(info) }
            Section { counts(info) }
            if !info.rewards.isEmpty {
                Section {
                    ForEach(info.rewards) { rewardRow($0) }
                    if let rewardError { Text(rewardError).font(.footnote).foregroundColor(.red) }
                } header: { Text("Your rewards") }
            }
            if info.referredBy == nil { claimSection }
            else if let claimed {
                Section { Label(claimed, systemImage: "checkmark.circle.fill").foregroundColor(primary) }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    // MARK: Sections

    private func header(_ info: SnagReferralInfo) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "gift.fill").font(.system(size: 30)).foregroundColor(primary)
                .frame(width: 60, height: 60).background(Circle().fill(primary.opacity(0.12)))
                .accessibilityHidden(true)
            let lines = rewardLines(info)
            if lines.isEmpty {
                Text("Share your link with friends.").font(.headline).multilineTextAlignment(.center)
            } else {
                ForEach(lines, id: \.self) { Text($0).font(.headline).multilineTextAlignment(.center) }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func rewardLines(_ info: SnagReferralInfo) -> [String] {
        var lines: [String] = []
        if info.inviteeReward.kind != "none", !info.inviteeReward.label.isEmpty {
            lines.append("Your friend gets \(info.inviteeReward.label).")
        }
        if info.referrerReward.kind != "none", !info.referrerReward.label.isEmpty {
            lines.append("You get \(info.referrerReward.label) when a friend subscribes.")
        }
        return lines
    }

    private func link(_ info: SnagReferralInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let c = info.code {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your code").font(.footnote).foregroundColor(.secondary)
                    Text(c).font(.system(.title2, design: .monospaced).weight(.bold)).textSelection(.enabled)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your code: \(c.map(String.init).joined(separator: " "))")
            }
            if let url = info.url {
                Text(url.absoluteString).font(.footnote).foregroundColor(.secondary).lineLimit(2).textSelection(.enabled)
            }
            let buttons = Group {
                Button { share(info) } label: {
                    Label("Share", systemImage: "square.and.arrow.up").font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .foregroundColor(theme.onPrimary).background(RoundedRectangle(cornerRadius: 12).fill(primary))
                }
                .accessibilityLabel("Share invite link")
                .accessibilityIdentifier("snag.referrals.share")
                Button { copy(info) } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .foregroundColor(primary).background(RoundedRectangle(cornerRadius: 12).stroke(primary, lineWidth: 1.5))
                }
                .accessibilityLabel(copied ? "Link copied" : "Copy invite link")
                .accessibilityIdentifier("snag.referrals.copy")
            }
            .buttonStyle(.plain) // two buttons in one list row
            if typeSize.isAccessibilitySize {
                VStack(spacing: 10) { buttons }
            } else {
                HStack(spacing: 10) { buttons }
            }
        }
        .padding(.vertical, 6)
    }

    private func counts(_ info: SnagReferralInfo) -> some View {
        HStack {
            stat(info.invited, "Invited")
            Divider()
            stat(info.qualified, "Qualified")
        }
        .padding(.vertical, 4)
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.title2.weight(.bold))
            Text(label).font(.footnote).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(n)")
    }

    private func rewardRow(_ r: SnagReferralReward) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(r.label.isEmpty ? "Reward" : r.label).font(.body.weight(.semibold))
                Text(r.role == "invitee" ? "For joining with an invite" : "For inviting a friend")
                    .font(.footnote).foregroundColor(.secondary)
            }
            Spacer(minLength: 8)
            if r.isRedeemable {
                Button { redeem(r) } label: {
                    if redeeming == r.id { ProgressView() } else { Text("Redeem").font(.subheadline.weight(.semibold)) }
                }
                .buttonStyle(.borderless)
                .disabled(redeeming != nil)
                .accessibilityLabel("Redeem \(r.label)")
            } else if r.status == "redeemed" {
                Label("Redeemed", systemImage: "checkmark.circle.fill").font(.footnote).foregroundColor(.secondary)
            } else if r.status == "waiting_for_code" {
                Text("On its way").font(.footnote).foregroundColor(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .onAppear {
            guard r.status == "ready", !reportedShown.contains(r.id) else { return }
            reportedShown.insert(r.id)
            Snag.referrals.markShown(r)
        }
    }

    private var claimSection: some View {
        Section {
            TextField("Invite code", text: $code)
                .textInputAutocapitalization(.characters)
                .disableAutocorrection(true)
                .submitLabel(.done)
                .onSubmit(claim)
                .accessibilityIdentifier("snag.referrals.code")
            Button(action: claim) {
                HStack {
                    Text("Apply code").fontWeight(.semibold)
                    if claiming { Spacer(); ProgressView() }
                }
            }
            .disabled(claiming || SnagReferrals.normalize(code).isEmpty)
            .accessibilityIdentifier("snag.referrals.apply")
        } header: {
            Text("Have an invite code?")
        } footer: {
            if let claimError { Text(claimError).foregroundColor(.red) }
        }
    }

    // MARK: Actions

    private func load() async {
        do {
            info = try await core.engagement.referralInfo()
            loadFailed = false
        } catch {
            Log.warning("Couldn't load referrals: \(error.localizedDescription)")
            if info == nil { loadFailed = true }
        }
    }

    private func share(_ info: SnagReferralInfo) {
        guard let text = info.shareMessage else { return }
        SnagReferrals.presentShareSheet(text, from: nil)
    }

    private func copy(_ info: SnagReferralInfo) {
        guard let text = info.url?.absoluteString ?? info.code else { return }
        UIPasteboard.general.string = text
        copied = true
        UIAccessibility.post(notification: .announcement, argument: "Link copied")
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }
    }

    private func claim() {
        guard !claiming, !SnagReferrals.normalize(code).isEmpty else { return }
        claiming = true
        claimError = nil
        Task {
            defer { claiming = false }
            do {
                let r = try await Snag.referrals.claim(code: code, source: .manual)
                if r.status == "rejected" {
                    claimError = SnagReferrals.message(forRejectReason: r.rejectReason)
                } else {
                    claimed = r.reward == nil ? "Invite applied." : "Invite applied. Your reward is above."
                    code = ""
                    await load()
                }
            } catch {
                claimError = "That didn’t work. Try again."
                Log.warning("Couldn't claim invite code: \(error.localizedDescription)")
            }
        }
    }

    private func redeem(_ r: SnagReferralReward) {
        redeeming = r.id
        rewardError = nil
        Task {
            defer { redeeming = nil }
            do {
                if try await Snag.referrals.perform(r) { await load() }
            } catch {
                rewardError = error.localizedDescription
            }
        }
    }
}
#endif
