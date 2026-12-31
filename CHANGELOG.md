## 0.2.19 — 2026-12-31

* Feedback: `Snag.presentFeedback()` opens the native Feedback screen, where users suggest features and vote on
  them, see known issues and report a problem (replies arrive in the messenger). The messenger home gets a
  "Feedback" row. Both appear only when feedback is switched on for the app in the dashboard; while it is off the
  call only logs.

## 0.2.18 — 2026-12-31

* Android: one messenger at a time. Opening the messenger while it is already open (a reply notification tapped, a
  second tap on your help button) goes to the conversation inside it instead of stacking another screen.
* Android: an in-app message that arrives while no screen is showing is kept and shown on the next screen.
* Android: notifications show the push's picture (https only), and a reply to the conversation already on screen
  no longer also shows as a notification.
* Android: an offer purchase that Google Play completes later (a pending payment, or a failed acknowledgement) is
  reported and acknowledged in a later session.
* iOS: when the server asks for uploads to be spaced out (off by default), a backlog is sent one batch per interval.
* Bundles Snag iOS 0.2.15 and Snag Android 0.2.13.

## 0.2.17 — 2026-12-31

* Fixed a crash on iOS when the server answered `503 sdk_disabled` with a very large or malformed `Retry-After`,
  and on Android a freeze on long messages with many `[` characters and unbounded image downloads.
* A link written inside a chat message, an article or an in-app message body is tappable only when it is a web
  address (or, on Android, a mail address). Other targets, including your app's own deep links, are shown as plain
  text. Buttons on in-app messages open links as before.
* A request made for one user is no longer sent as the next user when a logout or user switch happens while it
  waits; late chat events, unread counts and in-app messages for the previous user are dropped.
* Android: the bundled `cx.snag` packages can come only from this package's own folder, whatever other
  repositories the app declares.
* Snag iOS 0.2.14, Snag Android 0.2.12 (see their changelogs for the full list).

## 0.2.16 — 2026-12-31

* Referrals: a `custom` reward is now reserved on Snag's servers before your `setCustomRewardHandler` handler
  runs, so it is granted once however often Redeem is tapped and on however many of the user's devices. If the
  handler returns false or throws, the reservation is given back and the user can try again. If the app is killed
  mid-grant the reward can be tried again about two minutes later, so keep keying what you grant on `reward.id`.
* Android: a tap on a push Snag sent is now verified with a signature, so pushes Android showed itself while the
  app was in the background open their link and claim referral codes as before 0.2.14. Nothing to change in your
  app.
* Snag iOS 0.2.13, Snag Android 0.2.11.

## 0.2.15 — 2026-12-31

* New `Snag.reportPurchase({ productId, purchaseToken, orderId })`: report a purchase your app just made with its
  own store code, so Snag links it to the current user right away instead of at the next session start. On iOS
  the product id is enough; on Android pass the Google Play purchase token too.

## 0.2.14 — 2026-12-31

* Fixed: a custom referral reward could be granted more than once. Tapping Redeem repeatedly in the referral sheet,
  or calling `referrals.redeem()` again while the first call was running, ran your `setCustomRewardHandler`
  handler each time. It now runs once per reward in an app run; a reward already granted is only reported again.
* Fixed on iOS and Android: `deleteUser()` followed straight away by `logout()` or `identify()` could erase the next
  user and leave the one who asked in place, and a request that started in the middle of a logout or user switch
  could pick up the previous user's saved session.
* Android: notification taps the SDK can't prove it posted are routed with care, flags, real-time updates, chat
  pages and on-screen messages no longer cross a logout or user switch, events are ordered by time, and the
  real-time connection respects the kill switch. See the Android SDK 0.2.10 notes for the full list.
* Bundles the native Snag iOS SDK 0.2.12 and Android SDK 0.2.10.

## 0.2.12 — 2026-12-30

* Fixed: an event tracked just before `setAnalyticsEnabled(false)` could still be sent when a flush ran straight
  after it. Nothing queued is sent once analytics is off.
* Bundles the native Snag iOS SDK 0.2.10 and Android SDK 0.2.8.

## 0.2.13 — 2026-12-30

* Fixed: switching analytics off and back on in the same session recorded a second `app_opened`. A session now
  has one.
* Bundles the native Snag iOS SDK 0.2.11 and Android SDK 0.2.9.

## 0.2.11 — 2026-12-30

* New `Snag.setAnalyticsEnabled(enabled)` and `Snag.isAnalyticsEnabled()`: one switch for the user's analytics and
  ads choice, remembered across launches. Off stops events, ad revenue, attribution, iOS conversion values and the
  SnagAds ad context, and deletes events still waiting to be sent. Support chat, in-app messages, offers,
  referrals, feature flags, push and purchase status keep working.
* New `analyticsEnabled` option for `configure`, default true. Set false to collect nothing until the user agrees.
* Bundles the native Snag iOS SDK 0.2.9 and Android SDK 0.2.7.

## 0.2.10 — 2026-12-30

* iOS: fixed banners not responding to taps on iOS 18 and later. No click was recorded, the button's action didn't
  run and the banner stayed until its timer ran out.
* Bundles the native Snag iOS SDK 0.2.8. The Android SDK stays 0.2.6.

## 0.2.9 — 2026-12-30

* Calls made before `configure` finishes are no longer lost. `track`, `screen`, `setPushToken`, the level calls
  and the other calls that return nothing wait and run in order once `configure` has finished (up to 200).
* New `conversionValues` option (iOS): pass `false` when another SDK sets SKAdNetwork conversion values.
* iOS: adding Snag to an app people already use no longer counts them as new installs, and the privacy manifest
  declares the system uptime and file timestamp APIs the SDK uses.
* Android: offers work with Google Play Billing 8; a process started with no screen (a push or a background job)
  no longer records `app_opened`; existing users aren't marked `first_open`; a notification tap passed to the SDK
  twice counts once.
* `deleteUser()` works on iOS since 0.2.5; the README said otherwise.
* Bundles the native Snag iOS SDK 0.2.7 and Android SDK 0.2.6.

## 0.2.8 — 2026-12-30

* iOS: fixed `app_opened` sometimes being recorded twice on a cold launch when the first request to Snag was slow or
  failed. That inflated session counts and conversion value rules that count opens.
* Bundles the native Snag iOS SDK 0.2.6. The Android SDK stays 0.2.5.

## 0.2.7 — 2026-12-29

* Games: `Snag.levelStarted`, `levelCompleted`, `levelFailed`, `levelQuit`, `levelPaused`, `levelResumed` and
  `tutorialCompleted`, for Snag's game reports. Attempts, play time and one ending per start are handled natively.
* iOS: ad revenue counts in conversion values when the app's schema has it on (the Game preset).
* Bundles the native Snag iOS SDK 0.2.5 and Android SDK 0.2.5.

## 0.2.6 — 2026-12-27

* SnagAds for Meta conversions, opt-in with the config plugin option `{ "ads": true }`: `SnagAds.enable()`,
  `setTrackingAllowed`, `isTrackingAllowed` and `Snag.trackingAuthorizationDidChange()`. iOS compiles in the iOS SDK's
  SnagAds sources and privacy manifest; Android adds `cx.snag:snag-ads`. Without the option nothing changes.
* Bundles the native Snag Android SDK 0.2.4.

## 0.2.5 — 2026-12-27

* `Snag.deleteUser()` now works on iOS too (bundles the native Snag iOS SDK 0.2.4): it erases the user's data in Snag,
  drops their queued events and starts a fresh anonymous user. It used to reject with `unsupported` on iOS. Android
  SDK stays 0.2.3.

## 0.2.4 — 2026-12-25

* Bundles the native Snag Android SDK 0.2.3: in-app messages and messenger replies no longer crash the app on Android
  when a line starts with a long number followed by a period, such as "18005551234. Call us". iOS SDK stays 0.2.3.

## 0.2.3 — 2026-12-25

* Bundles the native Snag Android SDK 0.2.2 and iOS SDK 0.2.3. Android gets the reliability and privacy fixes iOS got
  in 0.2.2: logout and user switches take effect at once, even offline; events are only sent as the user who tracked
  them; one bad event can no longer block the queue; `flush()` fails when events were not delivered. See the
  [Android changelog](https://github.com/snagcx/snag-android/blob/main/CHANGELOG.md#022--2026-12-24).
* iOS: with SnagAds, ad context that includes device identifiers goes to `ads.snag.cx`, a dedicated tracking domain
  listed in the privacy manifest, and only when the user allowed tracking.

## 0.2.2 — 2026-12-24

* Bundles the native Snag iOS SDK 0.2.2 (Android stays 0.2.1): reliability and privacy fixes from two SDK reviews.
  Logout and user switches take effect at once, even offline; events are only sent as the user who tracked them;
  one bad event can no longer block the queue; `flush()` now fails when events were not delivered; IDs with spaces
  or `/` no longer crash on iOS 15–16. See the
  [iOS changelog](https://github.com/snagcx/snag-ios/blob/main/CHANGELOG.md#022--2026-12-24).

## 0.2.1 — 2026-12-24

* Bundles the native Snag iOS and Android SDKs 0.2.1: sessions report the build type (`store`, `test` or `debug`), so
  segments, flag rules and workflows can target TestFlight and other test builds.

## 0.2.0 — 2026-12-23

* Ad revenue: `Snag.trackAdRevenue({ value, currency, precision?, network?, format, adUnitId?, placement? })` records
  what one ad impression earned (reserved event `snag_ad_revenue`), so the dashboard shows ad revenue next to
  subscriptions and in-app purchases. Takes react-native-google-mobile-ads' `PAID` event values as they are (numeric
  `precision` included); numbers are sent as plain decimal strings so fractions of a cent survive. New
  `SnagAdRevenue` and `SnagAdRevenuePrecision` types. Needs the native iOS and Android SDKs with `trackAdRevenue`
  (run `npm run sync-native`).

* Feature flags and remote config: `Snag.flag(key, default)`, `Snag.config(key, default)` (the default's type picks
  string, number or boolean), `Snag.config(key)` for JSON values (undefined when not cached), `flagVariant(key)`,
  `flags()`, `refreshFlags()` and `addFlagsListener(listener)`. Reads are synchronous and come from the native SDKs'
  on-device cache; the native SDKs fetch at session start, after identify/logout and on foreground, and record
  `snag_flag_exposed` on the first read of each key per session. Bundles the updated native iOS and Android SDKs.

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
