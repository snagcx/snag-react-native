## 0.1.0

* First release. Bridges the native Snag iOS (0.1.0) and Android (0.1.0) SDKs for React Native and Expo, with the
  same calls as the Flutter plugin: configure, identify, traits, events, push, messenger, help center, theme,
  in-app messages, deep link and paywall hooks, cancel flow, offers with a custom purchase handler, and purchase
  sync. Adds `useSnagUnreadCount` and `useSnagUser` hooks and an Expo config plugin.
* Referrals: `Snag.referrals` with `info()`, `claim(code, source?)`, `handle(url)` (synchronous; claims invite links
  and opens the sheet for `snag://referrals`), `share()`, `presentSheet()`, `redeem(rewardOrId)`,
  `markShown(rewardOrId)` and `setCustomRewardHandler(handler)`, plus the `SnagReferralInfo`, `SnagReferralReward`,
  `SnagReferralRewardSummary`, `SnagReferralClaimResult` and `SnagReferralClaimSource` types. Android claims invites
  from the Play Install Referrer automatically. Bundles the updated native iOS and Android SDKs.
* Attribution: `Snag.setAttribution(data, provider)` passes AppsFlyer, Adjust, Branch or custom attribution to
  Snag (`SnagAttributionProvider`). The native SDKs send each distinct payload once per install and retry after
  network errors.
* Product analytics: `Snag.screen`, `onboardingStep`, `onboardingCompleted`, `paywallViewed`, `paywallClosed`
  (with the seconds spent on the paywall) and `purchaseRestored`. The native SDKs record `app_opened` at each
  session start (turn off with the `autoCapture: false` option) and attach the app version and a session id to
  every event. Bundles the updated native iOS and Android SDKs.
