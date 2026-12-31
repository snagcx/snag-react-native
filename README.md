# Snag React Native SDK

In-app support and engagement for subscription apps, for React Native and Expo. It's a thin bridge over the native
[iOS](https://github.com/snagcx/snag-ios) and [Android](https://github.com/snagcx/snag-android) SDKs, so the messenger, help center, in-app messages and cancel
flow are the same native screens. It's built with the Expo Modules API, so it works in:

- **Expo apps**, with a development build (`npx expo run:ios`, EAS Build). It doesn't run in Expo Go, like any
  package with native code.
- **Bare React Native apps** that have Expo modules installed (`npx install-expo-modules@latest`).

iOS 16.4+ (Expo's minimum) · Android 8.0+ (minSdk 26). Built and tested with Expo SDK 58 and React Native 0.88
(New Architecture); older Expo SDKs are untested.

## Install

```bash
npm install https://github.com/snagcx/snag-react-native/releases/download/0.2.19/snag-react-native-0.2.19.tgz
```

**Expo:** add the config plugin, then rebuild (`npx expo prebuild` or your next EAS build). It raises Android's
`minSdkVersion` to 26.

```json
{ "expo": { "plugins": ["@snag/react-native"] } }
```

**Bare React Native:** set `minSdkVersion = 26` in `android/build.gradle`, then `cd ios && pod install`.

## Quickstart

```ts
import Snag from '@snag/react-native';

// Once, when the app starts
await Snag.configure('pk_live_…');   // public SDK key from Settings → SDK keys

// After your user logs in
await Snag.identify(user.id, {
  userHash: user.snagHash,           // HMAC-SHA256(identity secret, user.id), computed on your server
  traits: { email: user.email, name: user.name, attributes: { plan: 'annual' } },
});

// Track what matters for segments and workflows (fire-and-forget)
Snag.track('session_completed', { minutes: 10 });

// On logout
await Snag.logout();
```

Calls that talk to Snag's servers return a Promise that rejects with an error whose `code` is one of
`not_configured`, `network`, `invalid_event_name`, `decoding`, `unsupported`, `no_activity`, `unknown_reward`, or the
API's own error code. Fire-and-forget calls (`track`, `present…`, `checkForInAppMessages`) never throw; failures are logged instead.

### Messenger

```tsx
import Snag, { useSnagUnreadCount } from '@snag/react-native';

Snag.presentMessenger();                        // or ({ conversationId: 'cv_…' }) / ({ startNewConversation: true })
Snag.presentHelpCenter();
Snag.presentArticle('ar_…');

// Unread badge
function HelpButton() {
  const unread = useSnagUnreadCount();
  return <Button title={unread ? `Help (${unread})` : 'Help'} onPress={() => Snag.presentMessenger()} />;
}

// Appearance (defaults come from the dashboard)
Snag.setTheme({ primary: '#4F46E5' });
```

`useSnagUser()` gives the current Snag user the same way. Outside components, use `Snag.addUnreadCountListener` and
`Snag.addUserChangeListener`, which return a subscription with `remove()`.

### Feedback

One screen where users suggest features and vote on them, see known issues and report a problem (with an optional
screenshot). Switch it on in the dashboard (Feedback); while it is off the call does nothing but log.

```ts
Snag.presentFeedback();
```

The messenger home shows a "Feedback" row too. Problem reports become conversations, so replies arrive in the
messenger.

### In-app messages, offers and cancel flow

In-app messages from workflows and broadcasts show automatically.

```ts
Snag.setOnPaywallRequested((placement) => showPaywall(placement ?? 'default'));
Snag.setOnDeepLink((url) => router.push(url));
await Snag.setInAppMessagesPaused(true);        // e.g. during onboarding

// "Cancel subscription" button: survey → offer / pause / chat / article → store subscription settings
const result = await Snag.presentCancelFlow(); // 'saved' | 'paused' | 'chatting' | 'proceededToCancel' | 'dismissed'
```

By default, offers are bought with StoreKit or Google Play Billing directly. If you buy through RevenueCat or your
own purchase code, set a handler, buy the offer, and return whether it went through. Throwing counts as not bought.

```ts
Snag.setPurchaseHandler(async (p) => {
  // p.offer.productId, p.offer.iosOfferId / androidBasePlanId / androidOfferId,
  // p.accountToken (StoreKit appAccountToken / Play obfuscatedAccountId), p.signature (iOS promo offers)
  return await myStore.buy(p);
});
```

If your app sells with its own store code (react-native-iap, expo-iap, …), report each completed purchase so Snag
links it to the current user right away instead of at the next session start:

```ts
await Snag.reportPurchase({
  productId: purchase.productId,
  purchaseToken: purchase.purchaseToken, // Android (Google Play); not needed on iOS
  orderId: purchase.orderId,             // Android, optional
});
```

On iOS Snag reads the App Store's latest transaction for the product. Snag never finishes, acknowledges or consumes
a purchase: your app does. The call rejects if the purchase couldn't be reported yet; the next sync tries again.

On Android, Snag's own Play Billing purchases need `com.android.billingclient:billing-ktx` in your app (RevenueCat
and react-native-iap already include it).

### Referrals

Each user gets an invite code and link (`https://snag.cx/r/{code}`); set up the program and its rewards in the
dashboard (Acquire → Referrals). Everything is on `Snag.referrals`.

```ts
import { Linking } from 'react-native';

// Invite links that open the app claim the code: https://snag.cx/r/CODE, any URL with ?snag_ref=CODE,
// snag://referrals?code=CODE. snag://referrals opens the referral sheet. Returns false for other URLs.
Linking.getInitialURL().then((url) => url && Snag.referrals.handle(url));
Linking.addEventListener('url', ({ url }) => {
  if (!Snag.referrals.handle(url)) router.push(url); // not a referral link: route it yourself
});

<Button title="Invite friends" onPress={() => Snag.referrals.presentSheet()} />  // link, Share/Copy, rewards, code field
<Button title="Share" onPress={() => Snag.referrals.share()} />                  // system share sheet with the share text

const info = await Snag.referrals.info();           // { enabled, code, url, shareText, invited, qualified, rewards, … }
const result = await Snag.referrals.claim('AB12CD'); // your own "Have an invite code?" field (source 'manual')
if (result.status === 'rejected') showError(result.rejectReason);
else if (result.reward) await Snag.referrals.redeem(result.reward);
```

`handle(url)` is synchronous on both platforms and returns whether the URL was a Snag referral link; the claim runs
in the background and failures are logged, not thrown. Call it after `configure`.

Rewards (`info.rewards`, `result.reward`) are handed over with `redeem(reward)` (or `redeem(reward.id)`):
`offer_code` opens the store's redeem page with the code filled in, `offer` buys the Snag offer (through your
purchase handler if you set one), and `custom` calls your handler. Snag then reports the reward as redeemed.
`markShown(reward)` reports that you showed a reward in your own UI (the native sheet does this itself). Rewards
are plain objects: `redeemUrl` is a string or null, `createdAt` an ISO 8601 string.

```ts
// custom rewards: grant reward.value (set in the dashboard) yourself; return true when granted
Snag.referrals.setCustomRewardHandler(async (reward) => {
  await api.grantCoins(reward.value);
  return true;
});
```

A custom reward is reserved on Snag's servers before your handler runs, so it is granted once however often Redeem
is tapped (in the native sheet or through `Snag.referrals.redeem()`) and on however many of the user's devices. If
your handler resolves false or throws, the reservation is given back and the user can try again. If the app is
killed in the middle of a grant the reward can be tried again about two minutes later, so key what you grant on
`reward.id`.

**iOS:** the App Store doesn't pass the invite on to a fresh install, so iOS invitees type the code into the sheet's
"Have an invite code?" field. For people who already have the app, set the program's iOS open URL in the dashboard
to your scheme, e.g. `myapp://referral?snag_ref={code}` (or a universal link): the invite page then shows "Already
have the app? Open it", and `handle(url)` claims the code from `snag_ref`.

**Android:** Play Store installs from an invite link carry the code in the Play Install Referrer, which Snag claims
once, on the first launch after install. Add `com.android.installreferrer:installreferrer:2.2` to
`android/app/build.gradle` for that (Snag skips it when the library is missing).

### Product analytics

Screens, onboarding and paywalls, for the dashboard's funnels, retention and paywall reports. Each call is an event
with a fixed name, so it also works in segments and workflow triggers. All of them are fire-and-forget.

```ts
Snag.screen('Home');                                           // screen_viewed
Snag.onboardingStep('pick_goal', 2);                           // onboarding_step (1 = first step)
Snag.onboardingCompleted();                                    // onboarding_completed
Snag.paywallViewed('main', { placement: 'onboarding' });       // paywall_viewed
Snag.paywallClosed('main', 'purchased', { productId: 'pro_annual' }); // paywall_closed, with seconds on it
Snag.purchaseRestored({ productId: 'pro_annual' });            // purchase_restored

await Snag.configure('pk_live_…', { autoCapture: false });     // no app_opened
```

With React Navigation, call `Snag.screen(route.name)` from the container's `onStateChange`.

Each session start (launch, or return after 30+ minutes) records `app_opened` with `first_open` on a new install.
Every event, `track()` included, carries the app version (without the build number) and a session id. Purchases
themselves come from the App Store and Google Play, not from these calls.

### Games: levels

For the dashboard's game reports (Settings → Game reports). Say what happened; the SDK counts attempts and measures the
time:

```ts
Snag.levelStarted(3); // each retry too
Snag.levelCompleted(3, { score: 1200 }); // or levelFailed(3, { reason: 'time_up' }), or levelQuit(3)
Snag.levelPaused(); // your pause menu, or while an ad plays
Snag.levelResumed();
Snag.tutorialCompleted({ seconds: 41 });
```

- **Attempts** go up each time the same level is started, and survive a relaunch.
- Each start gets **at most one ending**. An ending without a matching start is ignored, with a warning in the log.
- **Duration** leaves out time in the background and time between `levelPaused()` and `levelResumed()`.
- Going to the background isn't a quit. If the app is killed mid-level, `level_quit` is sent on the next launch.

[Game analytics guide](https://docs.snag.cx/guides/game-analytics)

### Ad revenue (AdMob)

Report what each ad impression earned, so the dashboard shows ad revenue next to subscriptions and in-app purchases
(total and daily revenue, per-user value, and revenue by acquisition source). First turn on impression-level ad
revenue in AdMob (**Settings → Impression-level ad revenue**), or AdMob never sends paid events. Then forward them
from [react-native-google-mobile-ads](https://docs.page/invertase/react-native-google-mobile-ads):

```ts
import { AdEventType, RewardedAd } from 'react-native-google-mobile-ads';

const rewarded = RewardedAd.createForAdRequest(adUnitId);
rewarded.addAdEventListener(AdEventType.PAID, ({ value, currency, precision }) => {
  Snag.trackAdRevenue({ value, currency, precision, format: 'rewarded', adUnitId, placement: 'extra_life' });
});

// Banners: <BannerAd unitId={bannerId} size={BannerAdSize.ANCHORED_ADAPTIVE_BANNER}
//   onPaid={({ value, currency, precision }) => Snag.trackAdRevenue({ value, currency, precision, format: 'banner', adUnitId: bannerId })} />
```

`value` is in major units of `currency` (e.g. `0.000123`, not micros); it's sent as a plain decimal string, and Snag
converts the currency to USD. `precision` takes AdMob's number as is, or `'estimated'`, `'publisher_provided'`,
`'precise'` or `'unknown'` (the default). `format` is `rewarded`, `interstitial`, `banner`, `app_open`, `native`,
`rewarded_interstitial` or your own; `network` defaults to `admob`. Calls with a value of zero or less, or no
currency, are ignored with a warning.

### Feature flags and remote config

Create flags in the dashboard; a `bool` flag is a feature flag, `string`, `number` and `json` flags are remote
config. Reads are synchronous: they come from the native SDK's on-device cache of the last fetch (kept across
launches), never block and never throw. Before the first fetch ever completes, for unknown keys, and when the cached
value's type doesn't match the default's, they return the default.

```ts
if (Snag.flag('new_onboarding', false)) showNewOnboarding();

const title = Snag.config('paywall_copy', 'Start your free trial'); // string
const freeLessons = Snag.config('free_lessons', 3);                // number: any JSON number
const plans = Snag.config('paywall_plans') as Plan[] | undefined;  // JSON, undefined when not cached
const variant = Snag.flagVariant('paywall_copy');                  // 'v2', 'override', … or null

const sub = Snag.addFlagsListener((flags) => setTitle(String(flags.paywall_copy ?? title)));
await Snag.refreshFlags(); // fetch now; resolves with every value
sub.remove();
```

Snag fetches when a session opens, after `identify` and `logout` (the old user's values are cleared first), and on
foreground once the server's refresh interval has passed. The first read of each cached key per session records
`snag_flag_exposed` with the variant, so experiments can group by it; `Snag.flags()` (every value) doesn't. Listeners
are called when a fetch changes the values, not for the values loaded at launch.

### Attribution from AppsFlyer, Adjust or Branch

Pass your attribution provider's result to Snag so the dashboard can show which ad network and campaign brought
each user (Apple Ads is collected on iOS without this). Pass the payload as is, from the provider's callback; it can
be called before the session opens. Each distinct payload is sent once per install (AppsFlyer and Adjust call back
on every launch), kept for a later launch if the network fails, and dropped if it's over 16 KB.

```ts
// react-native-appsflyer
appsFlyer.onInstallConversionData((res) => Snag.setAttribution(res.data, 'appsflyer'));

// react-native-adjust: in the attribution callback, or later with Adjust.getAttribution
adjustConfig.setAttributionCallback((attribution) => Snag.setAttribution({ ...attribution }, 'adjust'));

// react-native-branch
branch.subscribe(({ params }) => params && Snag.setAttribution(params, 'branch'));

// Your own attribution: `network` is required
Snag.setAttribution({ network: 'tiktok', campaign_id: '1789', campaign_name: 'Spring' }, 'custom');
```

### Push notifications

Upload your APNs key and FCM service account in the dashboard (Settings → Push). With
[expo-notifications](https://docs.expo.dev/versions/latest/sdk/notifications/):

```ts
import * as Notifications from 'expo-notifications';

// Token: APNs on iOS (hex), FCM on Android, which is what getDevicePushTokenAsync returns on each
const { data: token } = await Notifications.getDevicePushTokenAsync();
Snag.setPushToken(token);

// Taps
Notifications.addNotificationResponseReceivedListener((response) => {
  const { content, trigger } = response.notification.request;
  // iOS puts the APNs userInfo in trigger.payload; Android puts FCM data in content.data
  const data = (trigger as any)?.payload ?? content.data;
  Snag.handleNotification(data);
});

Snag.setOnNotificationOpened((n) => { /* route n.link yourself; otherwise reply pushes open the messenger */ });
```

With `@react-native-firebase/messaging`, pass `remoteMessage.data` to `Snag.handleNotification` from
`onNotificationOpenedApp` and `getInitialNotification`, and to `Snag.handleRemoteMessage(data, remoteMessage.notification)`
from `onMessage` to show Snag notifications while the app is open on Android.

On Android, the module also picks up a Snag notification tap from the launch intent, including one that arrives
before `configure` runs. Passing the same tap to `handleNotification` as well is fine: it is counted and routed once.

## Meta conversions (SnagAds, optional)

With SnagAds, Snag forwards installs, trials and purchases to Meta from its servers, so you don't need the Facebook
SDK. It collects advertising identifiers, so it's off unless you turn it on in the config plugin and rebuild:

```json
{ "plugins": [["@snag/react-native", { "ads": true }]] }
```

This adds SnagAds' privacy manifest (tracking) on iOS and the `AD_ID` permission on Android; declare the advertising
ID in Google Play's Data safety form.

```ts
import Snag, { SnagAds } from '@snag/react-native';

await SnagAds.enable();
// iOS: Snag never shows the tracking prompt. Show it yourself, then:
Snag.trackingAuthorizationDidChange();
// Your in-app "don't track me" setting:
await SnagAds.setTrackingAllowed(false);
```

Without the option, `SnagAds` calls reject with code `ads_not_enabled`. Connect Meta in Snag under
**Integrations → Meta conversions**.

## Consent

For a consent screen, one switch turns analytics and ads data on or off for the user. The choice is remembered
across launches.

```ts
// Collect nothing until the user agrees:
await Snag.configure('pk_live_...', { analyticsEnabled: false });
Snag.setAnalyticsEnabled(true);   // they agreed
Snag.setAnalyticsEnabled(false);  // they declined, or changed their mind later
Snag.isAnalyticsEnabled();
```

Off stops events (`track`, screens, onboarding, paywalls, levels, `app_opened`), ad revenue, attribution, iOS
conversion values and the SnagAds ad context, and deletes events still waiting to be sent. Support chat, in-app
messages, offers, the cancel flow, referrals, feature flags, push and purchase status keep working, so a session
with the device details is still opened. It doesn't delete what Snag already has: `Snag.deleteUser()` does that.
Without `analyticsEnabled: false`, data is collected until you call `setAnalyticsEnabled(false)`.

## Before `configure` finishes

`configure` is asynchronous. Calls that return nothing (`track`, `screen`, `setPushToken`, the level calls and the
like) made before it finishes are held and run in order once it has, so a screen that mounts first loses nothing.
Calls that return a promise, such as `identify`, still need `configure` to have finished: `await` it first.

## Conversion values (iOS)

Snag sets SKAdNetwork and AdAttributionKit conversion values from the schema in your dashboard. If another SDK
already sets them (an attribution provider, or the Meta or TikTok SDK), turn Snag's off so they don't overwrite
each other:

```ts
await Snag.configure('pk_live_…', { conversionValues: false });
```

## Platform differences

| | iOS | Android |
|---|---|---|
| `conversionValues` option | ✓ (SKAdNetwork and AdAttributionKit) | ignored |
| `setPushToken` | APNs token as hex | FCM token |
| `handleRemoteMessage` | reports only; show it via your notification handler | shows the notification |
| `apnsSandbox` option | ✓ | ignored |
| Purchase handler `signature` | set for promotional offers | always null |
| Referral invites on a fresh install | type the code (or open the app via `ios_open_url`) | claimed from the Play Install Referrer |
| `referrals.redeem` of an `offer_code` | App Store redeem page | Google Play redeem page |

`shouldShowInAppMessage` from the native SDKs isn't bridged: the native SDKs need an immediate answer, and a call
into JavaScript can't give one. Use `setInAppMessagesPaused` instead.

## Example app

```bash
cd example
npm install
npx expo prebuild
EXPO_PUBLIC_SNAG_APP_KEY=pk_… EXPO_PUBLIC_SNAG_API_URL=http://localhost:8010 npx expo run:ios
EXPO_PUBLIC_SNAG_APP_KEY=pk_… EXPO_PUBLIC_SNAG_API_URL=http://10.0.2.2:8010 npx expo run:android
```

Add `EXPO_PUBLIC_SNAG_SMOKE=1` to run the calls without anyone tapping. Each step prints `SMOKE <step>: <result>`
in the Metro console, which helps on a simulator you can't tap.

## Develop

```bash
npm install
npm test && npm run typecheck
npm run build                          # build/ (JS + types)

# After changing ios-sdk or android-sdk: refresh the copies this package ships
npm run sync-native                    # needs JDK 17+ for the Android build
```

The native SDKs ship inside this package:

- **iOS:** `ios/Snag/` is a copy of `../ios-sdk/Sources/Snag`, compiled into the `SnagReactNative` pod together with
  the bridge. The iOS SDK is a Swift package, and CocoaPods (which React Native uses) can't depend on one.
  `npm run check-native` (run before `npm pack`) fails if the copy is stale.
- **Android:** `android/maven/` holds `cx.snag:snag-android`, published from `../android-sdk`.

## License

MIT. See [LICENSE](LICENSE). Docs: [docs.snag.cx](https://docs.snag.cx). Help: hi@snag.cx.
