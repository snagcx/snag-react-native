/**
 * In-app support and engagement for React Native and Expo subscription apps: a thin wrapper around the native Snag
 * iOS and Android SDKs, so the messenger, help center, cancel flow and in-app messages are the native screens.
 *
 * ```ts
 * import Snag from '@snag/react-native';
 *
 * await Snag.configure('pk_live_…');
 * await Snag.identify(user.id, { userHash: user.snagHash, traits: { email: user.email } });
 * Snag.track('session_completed', { minutes: 10 });
 * Snag.presentMessenger();
 * ```
 */
import { useEffect, useState } from 'react';

import Native, { type NativeTheme, type NativeTraits } from './SnagNativeModule';
import type {
  SnagAdRevenue,
  SnagAdRevenuePrecision,
  SnagAttributionProvider,
  SnagCancelFlowResult,
  SnagError,
  SnagJSONValue,
  SnagNotification,
  SnagOfferPurchase,
  SnagOptions,
  SnagPaywallOutcome,
  SnagReferralClaimResult,
  SnagReferralClaimSource,
  SnagReferralInfo,
  SnagReferralReward,
  SnagSubscription,
  SnagTheme,
  SnagTraits,
  SnagUser,
} from './types';

export * from './types';

type DeepLinkHandler = (url: string) => void;
type PaywallHandler = (placement: string | null) => void;
type NotificationHandler = (notification: SnagNotification) => void;
type PurchaseHandler = (purchase: SnagOfferPurchase) => Promise<boolean> | boolean;
type CustomRewardHandler = (reward: SnagReferralReward) => Promise<boolean> | boolean;

const handlers: {
  deepLink: DeepLinkHandler | null;
  paywall: PaywallHandler | null;
  notificationOpened: NotificationHandler | null;
  purchase: PurchaseHandler | null;
  customReward: CustomRewardHandler | null;
} = { deepLink: null, paywall: null, notificationOpened: null, purchase: null, customReward: null };

let handlerListenersSetUp = false;

/** Native events that call the handlers are subscribed once, the first time they're needed. */
function ensureHandlerListeners() {
  if (handlerListenersSetUp) return;
  handlerListenersSetUp = true;
  Native.addListener('onDeepLink', ({ url }) => handlers.deepLink?.(url));
  Native.addListener('onPaywallRequested', ({ placement }) => handlers.paywall?.(placement ?? null));
  Native.addListener('onNotificationOpened', (n) => handlers.notificationOpened?.(n));
  Native.addListener('onPurchaseRequested', ({ requestId, purchase }) => {
    void runPurchase(requestId, purchase);
  });
  Native.addListener('onCustomRewardRequested', ({ reward }) => {
    void runCustomRewardFromSheet(reward);
  });
}

async function runPurchase(requestId: string, purchase: SnagOfferPurchase) {
  const handler = handlers.purchase;
  if (!handler) {
    Native.resolvePurchase(requestId, false, null);
    return;
  }
  try {
    Native.resolvePurchase(requestId, (await handler(purchase)) === true, null);
  } catch (e) {
    Native.resolvePurchase(requestId, false, e instanceof Error ? e.message : String(e));
  }
}

/** Custom rewards whose handler is running, and those it has granted in this app run, by reward id. */
const customRewardsInFlight = new Set<string>();
const customRewardsGranted = new Set<string>();

/**
 * Runs the app's handler for a custom reward at most once: a second Redeem tap or `redeem()` call while it runs
 * does nothing, and a reward it already granted is only reported again (the first report may not have reached
 * Snag), never granted twice. Resolves true when the reward is granted and reported.
 */
async function grantCustomReward(reward: SnagReferralReward, handler: CustomRewardHandler): Promise<boolean> {
  if (customRewardsGranted.has(reward.id)) return Native.redeemReferralReward(reward, true);
  if (customRewardsInFlight.has(reward.id)) return false;
  customRewardsInFlight.add(reward.id);
  try {
    if ((await handler(reward)) !== true) return false;
    customRewardsGranted.add(reward.id);
  } finally {
    customRewardsInFlight.delete(reward.id);
  }
  return Native.redeemReferralReward(reward, true);
}

/**
 * Redeem on a custom reward in the native referral sheet. The native SDK needed an answer at once and got "not
 * granted"; this runs the JS handler and, if it grants the reward, redeems it again so Snag reports it redeemed.
 * The sheet can ask again for the same reward (its button stays enabled until it reloads): see grantCustomReward.
 */
async function runCustomRewardFromSheet(reward: SnagReferralReward) {
  const handler = handlers.customReward;
  if (!handler) return;
  try {
    await grantCustomReward(reward, handler);
  } catch (e) {
    log(e);
  }
}

function snagError(code: string, message: string): SnagError {
  return Object.assign(new Error(message), { code });
}

/** A reward object as is, or the reward with this id from `info()`. */
async function referralReward(rewardOrId: SnagReferralReward | string): Promise<SnagReferralReward> {
  if (typeof rewardOrId !== 'string') return rewardOrId;
  const reward = (await Native.referralInfo()).rewards.find((r) => r.id === rewardOrId);
  if (!reward) throw snagError('unknown_reward', `Snag: no referral reward '${rewardOrId}' for this user`);
  return reward;
}

const referralClaimSources: readonly SnagReferralClaimSource[] = ['manual', 'link', 'install_referrer'];

function syncHandlers() {
  ensureHandlerListeners();
  try {
    Native.setHandlers(
      handlers.deepLink != null,
      handlers.paywall != null,
      handlers.notificationOpened != null,
      handlers.purchase != null,
      handlers.customReward != null,
    );
  } catch (e) {
    log(e);
  }
}

function log(e: unknown) {
  console.warn('[Snag]', e instanceof Error ? e.message : e);
}

let ready = false;
/** Fire-and-forget calls made before `configure` has finished, in order. Run once it has. */
const held: (() => Promise<unknown> | unknown)[] = [];
const MAX_HELD = 200;

function run(f: () => Promise<unknown> | unknown) {
  try {
    const r = f();
    if (r instanceof Promise) r.catch(log);
  } catch (e) {
    log(e);
  }
}

function isReady(): boolean {
  if (!ready) ready = safe(() => Native.isConfigured(), false);
  return ready;
}

/**
 * Fire-and-forget: errors are logged, never thrown. `configure` is asynchronous, and the native SDK drops what
 * arrives before it finishes, so calls made earlier (a screen or event from a component that mounts first) wait
 * here and run, in order, as soon as it has.
 */
function quiet(f: () => Promise<unknown> | unknown) {
  if (isReady()) return run(f);
  if (held.length < MAX_HELD) held.push(f);
  else log('More than 200 calls are waiting for Snag.configure, so this one was dropped. Call configure at startup.');
}

function releaseHeld() {
  ready = true;
  for (const f of held.splice(0)) run(f);
}

function nativeTraits(t: SnagTraits): NativeTraits {
  return {
    email: t.email ?? null,
    name: t.name ?? null,
    phone: t.phone ?? null,
    avatarUrl: t.avatarUrl ?? null,
    attributes: t.attributes ?? null,
  };
}

const attributionProviders: readonly SnagAttributionProvider[] = ['appsflyer', 'adjust', 'branch', 'custom'];

/**
 * Makes an attribution payload JSON-safe for the bridge: dates become ISO strings, `undefined` keys are dropped
 * (`null` in arrays), non-finite numbers become null, and anything else that isn't JSON (functions, class
 * instances) becomes a string.
 */
function jsonSafe(v: unknown, depth = 0): SnagJSONValue {
  if (v === null || v === undefined) return null;
  if (typeof v === 'string' || typeof v === 'boolean') return v;
  if (typeof v === 'number') return Number.isFinite(v) ? v : null;
  if (typeof v === 'bigint') return v.toString();
  if (v instanceof Date) return isNaN(v.getTime()) ? null : v.toISOString();
  if (depth > 20) return String(v);
  if (Array.isArray(v)) return v.map((x) => jsonSafe(x, depth + 1));
  const proto = typeof v === 'object' ? Object.getPrototypeOf(v) : undefined;
  if (proto === Object.prototype || proto === null) {
    const out: { [key: string]: SnagJSONValue } = {};
    for (const [k, x] of Object.entries(v as object)) if (x !== undefined) out[k] = jsonSafe(x, depth + 1);
    return out;
  }
  return String(v);
}

const adRevenuePrecisions: readonly SnagAdRevenuePrecision[] = ['estimated', 'publisher_provided', 'precise', 'unknown'];
/** AdMob's numeric precision (`RevenuePrecisions` / `AdValue.PrecisionType`), by value. */
const adMobPrecisions: readonly SnagAdRevenuePrecision[] = ['unknown', 'estimated', 'publisher_provided', 'precise'];

/**
 * An ad revenue amount as a plain decimal string ("0.000123"), never exponent notation, so a fraction of a cent
 * survives the bridge and JSON. Numbers are rounded to 10 decimal places. Null unless it's a finite number > 0.
 */
export function adRevenueValue(value: number | string): string | null {
  let s: string;
  if (typeof value === 'number') {
    if (!Number.isFinite(value) || value <= 0 || value >= 1e15) return null;
    s = value.toFixed(10);
  } else if (typeof value === 'string') {
    s = value.trim();
    if (!/^\d+(\.\d+)?$/.test(s)) return null;
  } else {
    return null;
  }
  s = s.replace(/^0+(?=\d)/, '');
  if (s.includes('.')) s = s.replace(/\.?0+$/, '');
  return /[1-9]/.test(s) ? s : null;
}

function adRevenuePrecision(p: SnagAdRevenuePrecision | number | undefined): SnagAdRevenuePrecision {
  if (typeof p === 'number') return adMobPrecisions[p] ?? 'unknown';
  return p != null && adRevenuePrecisions.includes(p) ? p : 'unknown';
}

/** `#RRGGBB` or `#AARRGGBB` → ARGB as an unsigned 32-bit integer. */
export function parseColor(hex: string): number {
  const m = /^#?([0-9a-f]{6}|[0-9a-f]{8})$/i.exec(hex.trim());
  if (!m) throw new TypeError(`Snag: '${hex}' isn't a color. Use #RRGGBB or #AARRGGBB.`);
  const digits = m[1].length === 6 ? `ff${m[1]}` : m[1];
  return parseInt(digits, 16);
}

function nativeTheme(t: SnagTheme): NativeTheme {
  return {
    primary: t.primary != null ? parseColor(t.primary) : null,
    onPrimary: parseColor(t.onPrimary ?? '#FFFFFF'),
    cornerRadius: t.cornerRadius ?? 18,
    colorScheme: t.colorScheme ?? null,
  };
}

/** True if a push payload (FCM `data`, or APNs `userInfo`) is Snag's. */
function isSnagNotification(data: Record<string, unknown> | null | undefined): boolean {
  return data != null && Object.prototype.hasOwnProperty.call(data, 'snag');
}

/** A flag read: never throws (errors are logged and give the fallback). */
function readFlag<T>(f: () => T, fallback: T): T {
  try {
    return f();
  } catch (e) {
    log(e);
    return fallback;
  }
}

/**
 * Remote config, synchronous and never throwing. With a default, returns the cached value when its JSON type matches
 * the default's, else the default: a string default reads `string` flags, a boolean default `bool` flags, and a
 * number default any JSON number (`3` stays `3`, `2.5` stays `2.5`). Without a default, returns the cached JSON value,
 * an object or array (a `json` flag), or undefined when the key isn't cached or holds anything else.
 */
function config(key: string, defaultValue: string): string;
function config(key: string, defaultValue: number): number;
function config(key: string, defaultValue: boolean): boolean;
function config(key: string): unknown | undefined;
function config(key: string, defaultValue?: string | number | boolean): unknown {
  switch (typeof defaultValue) {
    case 'undefined':
      return readFlag(() => Native.configJson(key) ?? undefined, undefined);
    case 'string':
      return readFlag(() => Native.configString(key, defaultValue), defaultValue);
    case 'number':
      return readFlag(() => Native.configNumber(key, defaultValue), defaultValue);
    case 'boolean':
      return readFlag(() => Native.configBool(key, defaultValue), defaultValue);
    default:
      log(`config('${key}'): the default must be a string, number or boolean; leave it out for JSON values`);
      return defaultValue ?? undefined;
  }
}

/**
 * Referrals: the user's invite link, invite codes and rewards (dashboard: Acquire → Referrals). Reached through
 * `Snag.referrals`.
 *
 * ```ts
 * Linking.addEventListener('url', ({ url }) => Snag.referrals.handle(url));
 * <Button title="Invite friends" onPress={() => Snag.referrals.presentSheet()} />
 * ```
 */
const referrals = {
  /** The user's link, counts and rewards. Snag creates the user's code the first time this is called. */
  info(): Promise<SnagReferralInfo> {
    return Native.referralInfo();
  },

  /**
   * Claims an invite code for the current user (trimmed and uppercased natively). A result with a reward shows
   * nothing by itself: pass `result.reward` to {@link redeem}. A rejected code resolves with `status: 'rejected'`
   * and a `rejectReason`; network and API errors reject.
   */
  claim(code: string, source: SnagReferralClaimSource = 'manual'): Promise<SnagReferralClaimResult> {
    if (!referralClaimSources.includes(source)) {
      return Promise.reject(
        new TypeError(`Snag.referrals.claim: unknown source '${String(source)}'. Use ${referralClaimSources.join(', ')}.`),
      );
    }
    return Native.claimReferral(code, source);
  },

  /**
   * Call with every URL that opens your app (`Linking.getInitialURL()` and `Linking.addEventListener('url')`).
   * Returns true, synchronously, when `url` is a Snag referral link — `https://snag.cx/r/{code}`, any URL with a
   * `snag_ref={code}` query item, `snag://referrals?code={code}` — and then claims the code in the background
   * (failures are logged, not thrown); `snag://referrals` opens the referral sheet. Returns false for other URLs.
   */
  handle(url: string): boolean {
    try {
      return Native.handleReferralUrl(url);
    } catch (e) {
      log(e);
      return false;
    }
  },

  /** Opens the system share sheet with the user's share text (or link). Logs and does nothing when the program is off. */
  share(): void {
    quiet(() => Native.shareReferral());
  },

  /**
   * Hands a reward over and reports it redeemed: `offer_code` opens the store's redeem page with the code filled in;
   * `offer` buys the offer (as `redeemOffer`, including your purchase handler); `custom` calls your
   * `setCustomRewardHandler` handler. Takes a reward from `info()` / `claim()` or its id. Resolves true when it was
   * handed over; false when it isn't redeemable yet (`waiting_for_code`) or the user cancelled. Rejects when the
   * offer purchase fails, the id is unknown (`unknown_reward`), or the custom handler throws.
   */
  async redeem(rewardOrId: SnagReferralReward | string): Promise<boolean> {
    const reward = await referralReward(rewardOrId);
    if (reward.kind !== 'custom') return Native.redeemReferralReward(reward, false);
    if (reward.status !== 'ready' && reward.status !== 'delivered') return false;
    const handler = handlers.customReward;
    if (!handler) {
      log('A custom referral reward needs Snag.referrals.setCustomRewardHandler');
      return false;
    }
    return grantCustomReward(reward, handler);
  },

  /** Reports that the user saw a reward (`ready` → `delivered`). The native sheet does this itself. Never throws. */
  markShown(rewardOrId: SnagReferralReward | string): void {
    quiet(async () => Native.markReferralRewardShown(await referralReward(rewardOrId)));
  },

  /**
   * The native referral screen: the user's link and code with Share and Copy, both rewards, invite counts, a "Have an
   * invite code?" field and the rewards with a Redeem button each.
   */
  presentSheet(): void {
    quiet(() => Native.presentReferralSheet());
  },

  /**
   * Grants `custom` rewards (the value you set in the dashboard is in `reward.value`). Return (or resolve) true when
   * granted; Snag then reports the reward redeemed. Called by `redeem()` and by Redeem in the native sheet. From the
   * sheet, the reward is reported once your handler resolves true, but the open sheet still shows Redeem until it
   * reloads; throwing there counts as not granted.
   *
   * Snag calls your handler once per reward in an app run, however often Redeem is tapped. The reward is reported
   * redeemed after your handler grants it, so if the app closes in between it can be offered again on the next
   * launch: make the grant safe to repeat by keying it on `reward.id`.
   */
  setCustomRewardHandler(handler: CustomRewardHandler | null): void {
    handlers.customReward = handler;
    syncHandlers();
  },
};

/**
 * Every method is on this object. Calls that talk to Snag's servers return a Promise that rejects with a
 * {@link SnagError} when they fail; fire-and-forget calls (`track`, `presentMessenger`, …) never throw.
 */
const Snag = {
  // --- setup --------------------------------------------------------------------------------------------------

  /**
   * Starts the SDK and opens a session for the current (anonymous or remembered) user. Call once, early, with
   * your public SDK key (Settings → SDK keys). Never ship a secret key (`sk_…`).
   */
  async configure(appKey: string, options: SnagOptions = {}): Promise<void> {
    if (!appKey.startsWith('pk_')) {
      const shown = appKey.length > 6 ? `${appKey.slice(0, 6)}…` : appKey;
      throw new TypeError(
        `Snag.configure needs a public SDK key (pk_…), got '${shown}'. Never ship a secret key (sk_…) in an app.`,
      );
    }
    ensureHandlerListeners();
    await Native.configure(appKey, {
      apiUrl: options.apiUrl ?? 'https://api.snag.cx',
      flushIntervalSeconds: options.flushIntervalSeconds ?? 15,
      flushAt: options.flushAt ?? 20,
      maxQueuedEvents: options.maxQueuedEvents ?? 1000,
      logLevel: options.logLevel ?? 'warning',
      observePurchases: options.observePurchases ?? true,
      collectAppleAdsAttribution: options.collectAppleAdsAttribution ?? true,
      apnsSandbox: options.apnsSandbox ?? null,
      autoCapture: options.autoCapture ?? true,
      conversionValues: options.conversionValues ?? true,
      analyticsEnabled: options.analyticsEnabled ?? true,
    });
    syncHandlers();
    releaseHeld();
  },

  isConfigured(): boolean {
    return Native.isConfigured();
  },

  /** Version of the native SDK this app runs (iOS or Android). */
  nativeSdkVersion(): string {
    return Native.nativeSdkVersion();
  },

  // --- identity -----------------------------------------------------------------------------------------------

  /** Links this device to your user. `userHash` is HMAC-SHA256(identity secret, userId), computed on your server. */
  identify(userId: string, opts: { userHash?: string; traits?: SnagTraits } = {}): Promise<SnagUser> {
    return Native.identify(userId, opts.userHash ?? null, opts.traits ? nativeTraits(opts.traits) : null);
  },

  setTraits(traits: SnagTraits): Promise<SnagUser> {
    return Native.setTraits(nativeTraits(traits));
  },

  /** Sets custom attributes. A `null` value deletes the attribute. */
  setAttributes(attributes: Record<string, SnagJSONValue>): Promise<SnagUser> {
    return Native.setTraits(nativeTraits({ attributes }));
  },

  /** Signs out: flushes events, stops push for this user and starts a fresh anonymous session. */
  /**
   * iOS: call after your app showed the App Tracking Transparency prompt and the user answered. With SnagAds on, the
   * ad context is sent again. Does nothing on Android or without SnagAds.
   */
  trackingAuthorizationDidChange(): void {
    Native.trackingAuthorizationDidChange();
  },

  /**
   * Turns analytics and ads data on or off for this user, for your consent screen. The choice is remembered across
   * launches (per install; logout doesn't reset it).
   *
   * Off stops events (`track`, screens, onboarding, paywalls, levels, `app_opened`), ad revenue, attribution,
   * iOS conversion values and the SnagAds ad context, and deletes events still waiting to be sent. Support chat,
   * in-app messages, offers, referrals, feature flags, push and purchase status keep working. It doesn't delete
   * what Snag already has: use `deleteUser()` for that.
   *
   * To collect nothing until the user agrees, configure with `analyticsEnabled: false` and call
   * `setAnalyticsEnabled(true)` when they do.
   */
  setAnalyticsEnabled(enabled: boolean): void {
    quiet(() => Native.setAnalyticsEnabled(enabled));
  },

  /** Whether analytics and ads data is being collected. False until `configure` has finished. */
  isAnalyticsEnabled(): boolean {
    return isReady() ? Native.isAnalyticsEnabled() : false;
  },

  logout(): Promise<void> {
    return Native.logout();
  },

  /**
   * Erases this user's data in Snag (GDPR) and drops their queued events, then starts a fresh anonymous session.
   * Rejects, changing nothing, if Snag can't be reached; call it again.
   */
  deleteUser(): Promise<void> {
    return Native.deleteUser();
  },

  currentUser(): SnagUser | null {
    return Native.currentUser();
  },

  /** The current user's store account token (null until a session opens). See {@link SnagUser.appAccountToken}. */
  appAccountToken(): string | null {
    return Native.appAccountToken();
  },

  /** Called when the session's user changes (identify, logout, profile updates from the server). */
  addUserChangeListener(listener: (user: SnagUser) => void): SnagSubscription {
    return Native.addListener('onUserChange', listener);
  },

  // --- events -------------------------------------------------------------------------------------------------

  /** Records an event for segments and workflows. Queued on disk and sent in batches. */
  track(name: string, properties: Record<string, SnagJSONValue> = {}): void {
    quiet(() => Native.track(name, properties));
  },

  /** Sends queued events now. */
  flush(): Promise<void> {
    return Native.flush();
  },

  // --- product analytics --------------------------------------------------------------------------------------
  // Screens, onboarding and paywalls, for the dashboard's funnels, retention and paywall reports. Each call is an
  // event with a fixed name, so it also works in segments and workflow triggers.

  /** Records a screen view (`screen_viewed`). */
  screen(name: string, properties: Record<string, SnagJSONValue> = {}): void {
    quiet(() => Native.screen(name, properties));
  },

  /** Records reaching an onboarding step (`onboarding_step`). `index` orders the steps in reports (1 = first). */
  onboardingStep(step: string, index: number): void {
    quiet(() => Native.onboardingStep(step, index));
  },

  /** Records finishing onboarding (`onboarding_completed`). The funnel's "onboarding done" step. */
  onboardingCompleted(): void {
    quiet(() => Native.onboardingCompleted());
  },

  /** Records a paywall being shown (`paywall_viewed`). `paywall` names the design, `placement` where it was shown. */
  paywallViewed(paywall: string, opts: { placement?: string } = {}): void {
    quiet(() => Native.paywallViewed(paywall, opts.placement ?? null));
  },

  /**
   * Records a paywall closing (`paywall_closed`), with the seconds since `paywallViewed` for the same paywall
   * (measured natively).
   */
  paywallClosed(
    paywall: string,
    outcome: SnagPaywallOutcome,
    opts: { productId?: string; placement?: string } = {},
  ): void {
    quiet(() => Native.paywallClosed(paywall, outcome, opts.productId ?? null, opts.placement ?? null));
  },

  /** Records a successful "Restore purchases" (`purchase_restored`). Purchases themselves come from the stores. */
  purchaseRestored(opts: { productId?: string } = {}): void {
    quiet(() => Native.purchaseRestored(opts.productId ?? null));
  },

  // --- games --------------------------------------------------------------------------------------------------
  // Levels and the tutorial, for the dashboard's game reports. The native SDK counts the attempts and measures the
  // time, so a game only says what happened: `attempt` goes up each time the same level is started and survives a
  // relaunch; each start gets at most one ending; `duration_s` leaves out the background and time between
  // levelPaused() and levelResumed(). Going to the background isn't a quit: if the app is killed mid-level,
  // `level_quit` is sent on the next launch. Levels are whole numbers from 1.

  /** Records starting a level (`level_started`). Call it again for each retry. */
  levelStarted(level: number): void {
    quiet(() => Native.levelStarted(level));
  },

  /** Records finishing the level (`level_completed`). Ignored, with a warning, unless that level was started. */
  levelCompleted(level: number, opts: { score?: number } = {}): void {
    quiet(() => Native.levelCompleted(level, opts.score == null ? null : Math.round(opts.score)));
  },

  /** Records losing the level (`level_failed`). `reason` is a short name such as `time_up`. */
  levelFailed(level: number, opts: { reason?: string } = {}): void {
    quiet(() => Native.levelFailed(level, opts.reason ?? null));
  },

  /** Records leaving the level before it ended (`level_quit`), for example from a pause menu. */
  levelQuit(level: number): void {
    quiet(() => Native.levelQuit(level));
  },

  /** Stops the level's clock (a pause menu, an ad). Backgrounding the app does this on its own. */
  levelPaused(): void {
    quiet(() => Native.levelPaused());
  },

  /** Starts the level's clock again. */
  levelResumed(): void {
    quiet(() => Native.levelResumed());
  },

  /** Records finishing the tutorial (`tutorial_completed`), with how long it took if you measured it. */
  tutorialCompleted(opts: { seconds?: number } = {}): void {
    quiet(() => Native.tutorialCompleted(opts.seconds ?? null));
  },

  // --- attribution ------------------------------------------------------------------------------------------

  /**
   * Passes your attribution provider's result (AppsFlyer, Adjust, Branch, or your own `custom` keys) to Snag, so
   * the dashboard can show which ad network and campaign brought each user. Call it from the provider's callback
   * with the payload as is, before or after `configure` opens a session.
   *
   * The native SDK sends each distinct payload once per install (AppsFlyer and Adjust call back on every launch;
   * repeats are skipped), keeps it for a later launch if the network fails, and drops payloads over 16 KB.
   * Fire-and-forget: never throws.
   */
  setAttribution(data: Record<string, unknown>, provider: SnagAttributionProvider): void {
    if (!attributionProviders.includes(provider)) {
      log(`setAttribution: unknown provider '${String(provider)}'. Use ${attributionProviders.join(', ')}.`);
      return;
    }
    if (data == null || typeof data !== 'object' || Array.isArray(data)) {
      log('setAttribution: data must be an object (the provider\'s attribution payload).');
      return;
    }
    quiet(() => Native.setAttribution(jsonSafe(data) as Record<string, SnagJSONValue>, provider));
  },

  // --- ad revenue -------------------------------------------------------------------------------------------

  /**
   * Records what one ad impression earned (reserved event `snag_ad_revenue`), so the dashboard shows ad revenue
   * next to subscriptions and in-app purchases. Call it from your ad SDK's paid event; with
   * react-native-google-mobile-ads pass the `PAID` event's `value`, `currency` and `precision` as they are.
   * `value` is in major units of `currency` (not micros). Ignored, with a warning, unless value > 0 and currency is
   * set. Fire-and-forget: never throws.
   */
  trackAdRevenue(revenue: SnagAdRevenue): void {
    const value = adRevenueValue(revenue?.value);
    if (value == null) {
      log(`trackAdRevenue: value must be a number > 0 in major currency units (got ${String(revenue?.value)}); ignored`);
      return;
    }
    const currency = typeof revenue.currency === 'string' ? revenue.currency.trim().toUpperCase() : '';
    if (!currency) {
      log('trackAdRevenue: currency is blank; ignored');
      return;
    }
    const network = typeof revenue.network === 'string' && revenue.network.trim() ? revenue.network.trim() : 'admob';
    const format = typeof revenue.format === 'string' ? revenue.format.trim() : '';
    quiet(() =>
      Native.trackAdRevenue(
        value,
        currency,
        adRevenuePrecision(revenue.precision),
        network,
        format,
        revenue.adUnitId?.trim() || null,
        revenue.placement?.trim() || null,
      ),
    );
  },

  // --- feature flags and remote config ----------------------------------------------------------------------
  // Values come from the native SDK's on-device cache of the last fetch (persisted across launches), so reads are
  // synchronous, never block and never throw. Before the first fetch ever completes, and for unknown keys, they
  // return the default. Snag fetches when a session opens, after `identify` and `logout`, and on foreground once the
  // server's refresh interval has passed. The first read of each key per session that returns a cached value records
  // `snag_flag_exposed` with its variant, so experiments can group by it.

  /**
   * A feature flag: the cached value when it's a boolean, else `defaultValue`.
   *
   * ```ts
   * if (Snag.flag('new_onboarding', false)) showNewOnboarding();
   * ```
   */
  flag(key: string, defaultValue: boolean): boolean {
    return readFlag(() => Native.flag(key, defaultValue), defaultValue);
  },

  /**
   * A remote config value; see {@link config}. The default's type picks the flag type to read.
   *
   * ```ts
   * const title = Snag.config('paywall_copy', 'Start your free trial');
   * const freeLessons = Snag.config('free_lessons', 3);
   * const plans = Snag.config('paywall_plans') as Plan[] | undefined;
   * ```
   */
  config,

  /** The variant the user was served for `key` (`'on'`, `'v2'`, `'override'`, …), or null when it isn't cached. */
  flagVariant(key: string): string | null {
    return readFlag(() => Native.flagVariant(key) ?? null, null);
  },

  /** Every cached flag and config value by key. Doesn't record exposures. Empty before the first fetch. */
  flags(): Record<string, unknown> {
    return readFlag(() => Native.flags() ?? {}, {});
  },

  /**
   * Fetches the flags now and resolves with every value. On failure it rejects with a {@link SnagError} and the
   * cached values stay in place.
   */
  refreshFlags(): Promise<Record<string, unknown>> {
    return Native.refreshFlags();
  },

  /**
   * Called with every value whenever a fetch changes them (including the first fetch after install or a user
   * change), not for the values loaded from the device at launch.
   *
   * ```ts
   * const sub = Snag.addFlagsListener((flags) => setPaywallCopy(flags.paywall_copy));
   * sub.remove();
   * ```
   */
  addFlagsListener(listener: (flags: Record<string, unknown>) => void): SnagSubscription {
    return Native.addListener('onFlagsChanged', ({ flags }) => listener(flags));
  },

  // --- push ---------------------------------------------------------------------------------------------------

  /**
   * Android: the FCM registration token. iOS: the APNs device token as hex (what
   * `Notifications.getDevicePushTokenAsync()` from expo-notifications returns on each platform).
   */
  setPushToken(token: string): void {
    quiet(() => Native.setPushToken(token));
  },

  isSnagNotification,

  /**
   * Call when the user taps a notification. Records the open and routes it: the messenger for replies, the deep
   * link, or your `setOnNotificationOpened` handler. Resolves false for notifications that aren't Snag's. On
   * Android, taps on notifications Snag showed itself are handled automatically.
   */
  async handleNotification(data: Record<string, unknown> | null | undefined): Promise<boolean> {
    if (!data || !isSnagNotification(data)) return false;
    return Native.handleNotification(data);
  },

  /**
   * Android: call for a push that arrives while the app is open (e.g. `messaging().onMessage`) to show a Snag
   * notification; the system shows it in the background. iOS: resolves whether it's Snag's; present it from your
   * notification handler.
   */
  async handleRemoteMessage(
    data: Record<string, unknown> | null | undefined,
    notification: { title?: string | null; body?: string | null; imageUrl?: string | null } = {},
  ): Promise<boolean> {
    if (!data || !isSnagNotification(data)) return false;
    return Native.handleRemoteMessage(
      data,
      notification.title ?? null,
      notification.body ?? null,
      notification.imageUrl ?? null,
    );
  },

  /** Route opened Snag notifications yourself. While set, Snag doesn't open the messenger or deep links for them. */
  setOnNotificationOpened(handler: NotificationHandler | null): void {
    handlers.notificationOpened = handler;
    syncHandlers();
  },

  /** When true (default), tapping a reply notification opens the messenger at that conversation. */
  setOpensMessengerForReplies(value: boolean): void {
    Native.setOpensMessengerForReplies(value);
  },

  // --- messenger ----------------------------------------------------------------------------------------------

  unreadCount(): number {
    return Native.unreadCount();
  },

  /** Called with the unread message count whenever it changes. See also {@link useSnagUnreadCount}. */
  addUnreadCountListener(listener: (count: number) => void): SnagSubscription {
    return Native.addListener('onUnreadCountChange', ({ count }) => listener(count));
  },

  /** Messenger appearance; overrides the colors set in the dashboard. */
  setTheme(theme: SnagTheme): void {
    Native.setTheme(nativeTheme(theme));
  },

  presentMessenger(opts: { conversationId?: string; startNewConversation?: boolean } = {}): void {
    quiet(() => Native.presentMessenger(opts.conversationId ?? null, opts.startNewConversation ?? false));
  },

  presentHelpCenter(): void {
    quiet(() => Native.presentHelpCenter());
  },

  presentArticle(id: string): void {
    quiet(() => Native.presentArticle(id));
  },

  // --- in-app messages ----------------------------------------------------------------------------------------

  /** Hold in-app messages (e.g. during onboarding or checkout). Waiting messages show once you resume. */
  setInAppMessagesPaused(paused: boolean): Promise<void> {
    return Native.setInAppMessagesPaused(paused);
  },

  /** Fetch in-app messages now (they're also fetched on launch, on foreground and live while the app is open). */
  checkForInAppMessages(): void {
    quiet(() => Native.checkForInAppMessages());
  },

  /**
   * Handle links from in-app messages and notifications yourself (e.g. with expo-router). While set, Snag never
   * opens links on its own.
   */
  setOnDeepLink(handler: DeepLinkHandler | null): void {
    handlers.deepLink = handler;
    syncHandlers();
  },

  /** Open your paywall (Superwall, RevenueCat Paywalls, your own) for the dashboard's placement. */
  setOnPaywallRequested(handler: PaywallHandler | null): void {
    handlers.paywall = handler;
    syncHandlers();
  },

  // --- retention ----------------------------------------------------------------------------------------------

  /**
   * The cancel-intent flow for your "Cancel subscription" button: survey, then offer, pause, chat or article,
   * then the store's subscription settings.
   */
  presentCancelFlow(): Promise<SnagCancelFlowResult> {
    return Native.presentCancelFlow();
  },

  /**
   * Redeems an offer by id or key: StoreKit 2 / Google Play Billing by default, or your purchase handler. Resolves
   * true if the user bought it, false if they cancelled.
   */
  redeemOffer(idOrKey: string): Promise<boolean> {
    return Native.redeemOffer(idOrKey);
  },

  /** Reports this user's current store purchases to Snag now (already-reported ones are skipped). */
  syncPurchases(): Promise<void> {
    return Native.syncPurchases();
  },

  /**
   * Reports a purchase your app just made with its own store code, so Snag links it to the current user right away
   * instead of at the next session start. Call it once the purchase has completed (not while it is pending).
   *
   * - iOS: `productId` is enough; Snag reads the App Store's latest transaction for that product.
   * - Android: also pass the Google Play `purchaseToken` (and `orderId` if you have it).
   *
   * Snag never finishes, acknowledges or consumes the purchase: your app does. Rejects if it couldn't be reported
   * yet; the next sync tries again.
   */
  reportPurchase(purchase: { productId: string; purchaseToken?: string | null; orderId?: string | null }): Promise<void> {
    return Native.reportPurchase(purchase.productId, purchase.purchaseToken ?? null, purchase.orderId ?? null);
  },

  /**
   * Buy offers through your own stack (RevenueCat, …) instead of Snag's store call. Return true when the purchase
   * completed; throwing counts as not purchased.
   */
  setPurchaseHandler(handler: PurchaseHandler | null): void {
    handlers.purchase = handler;
    syncHandlers();
  },

  // --- referrals ----------------------------------------------------------------------------------------------

  /** Invite links, invite codes and rewards. See {@link referrals}. */
  referrals,
};

export default Snag;
export { Snag };

/**
 * Server-side forwarding to Meta (backend docs/AD_ATTRIBUTION.md §9.3). Opt in with the config plugin option
 * `["@snag/react-native", { "ads": true }]` and rebuild: it adds the native SnagAds code, its privacy manifest on
 * iOS and the AD_ID permission on Android. Without it every call rejects with code `ads_not_enabled`.
 *
 * Snag never shows the iOS tracking prompt: show it yourself, then call `Snag.trackingAuthorizationDidChange()`.
 * Only people who allow ad tracking are forwarded.
 */
export const SnagAds = {
  /** Starts sending the device's ad context after each session opens. Call after `Snag.configure`. */
  enable(): Promise<void> {
    return Native.adsEnable();
  },
  /** Your in-app "don't track me" setting. Persisted; default true. */
  setTrackingAllowed(allowed: boolean): Promise<void> {
    return Native.adsSetTrackingAllowed(allowed);
  },
  /** The value set with `setTrackingAllowed` (default true). */
  isTrackingAllowed(): Promise<boolean> {
    return Native.adsIsTrackingAllowed();
  },
};

// --- hooks ----------------------------------------------------------------------------------------------------

/** The unread message count, kept up to date. For a badge on your support button. */
export function useSnagUnreadCount(): number {
  const [count, setCount] = useState(() => safe(() => Native.unreadCount(), 0));
  useEffect(() => {
    const sub = Snag.addUnreadCountListener(setCount);
    setCount(safe(() => Native.unreadCount(), 0));
    return () => sub.remove();
  }, []);
  return count;
}

/** The current Snag user, kept up to date. Null before `configure` opens a session. */
export function useSnagUser(): SnagUser | null {
  const [user, setUser] = useState(() => safe(() => Native.currentUser(), null));
  useEffect(() => {
    const sub = Snag.addUserChangeListener(setUser);
    setUser(safe(() => Native.currentUser(), null));
    return () => sub.remove();
  }, []);
  return user;
}

function safe<T>(f: () => T, fallback: T): T {
  try {
    return f();
  } catch {
    return fallback;
  }
}
