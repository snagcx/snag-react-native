export type SnagLogLevel = 'debug' | 'info' | 'warning' | 'error' | 'none';

/** A JSON value: attributes and event properties accept these. */
export type SnagJSONValue = string | number | boolean | null | SnagJSONValue[] | { [key: string]: SnagJSONValue };

/** Options for `Snag.configure`. The defaults suit production apps. */
export interface SnagOptions {
  /**
   * API base URL. Default `https://api.snag.cx`. Local development: `http://localhost:8010` (iOS simulator) or
   * `http://10.0.2.2:8010` (Android emulator).
   */
  apiUrl?: string;
  /** How often queued events are sent, in seconds. Default 15. */
  flushIntervalSeconds?: number;
  /** Send as soon as this many events are queued. Default 20. */
  flushAt?: number;
  /** Events kept on disk while offline; the oldest are dropped beyond this. Default 1000. */
  maxQueuedEvents?: number;
  /** Default `warning`. */
  logLevel?: SnagLogLevel;
  /** Report App Store / Google Play purchases to Snag so subscription state links to this user. Default true. */
  observePurchases?: boolean;
  /**
   * iOS only: send this install's Apple Ads attribution token (AdServices) to Snag once, so Snag can show which
   * campaign and keyword brought each user. No ATT prompt needed. Default true.
   */
  collectAppleAdsAttribution?: boolean;
  /** iOS only: APNs environment for the push token. Leave unset to detect it from the provisioning profile. */
  apnsSandbox?: boolean;
  /**
   * Record an `app_opened` event at each session start (launch, or return after 30+ minutes), for retention,
   * funnels and churn risk. Screens, onboarding and paywalls are only recorded when you call their methods.
   * Default true.
   */
  autoCapture?: boolean;
  /**
   * iOS only: let Snag set SKAdNetwork and AdAttributionKit conversion values from the schema in your dashboard.
   * Turn it off when another SDK (an attribution provider, or the Meta or TikTok SDK) already sets them: only one
   * should, or they overwrite each other. Default true.
   */
  conversionValues?: boolean;
  /**
   * Whether analytics and ads data is collected before your app has called `Snag.setAnalyticsEnabled`. Set false to
   * collect nothing until the user consents. Once `setAnalyticsEnabled` has been called, its value is remembered
   * and this is ignored. Default true.
   */
  analyticsEnabled?: boolean;
}

/**
 * The attribution provider whose result is passed to `Snag.setAttribution`. `custom` takes your own keys:
 * `network` (required) and optionally `campaign_id`, `campaign_name`, `ad_group_id`, `ad_group_name`, `ad_id`,
 * `ad_name`, `country`.
 */
export type SnagAttributionProvider = 'appsflyer' | 'adjust' | 'branch' | 'custom';

/**
 * How exact an ad impression's revenue is (`Snag.trackAdRevenue`), as AdMob reports it. `trackAdRevenue` also takes
 * AdMob's numeric precision (react-native-google-mobile-ads `RevenuePrecisions`: 0 unknown, 1 estimated,
 * 2 publisher provided, 3 precise).
 */
export type SnagAdRevenuePrecision = 'estimated' | 'publisher_provided' | 'precise' | 'unknown';

/** One ad impression's revenue, for `Snag.trackAdRevenue`. */
export interface SnagAdRevenue {
  /**
   * What the impression earned, in major units of `currency` (e.g. `0.000123` USD; not micros). A string is sent as
   * is; a number is formatted to at most 10 decimal places.
   */
  value: number | string;
  /** ISO 4217 code, e.g. `USD`. Snag converts to USD. */
  currency: string;
  /** Default `unknown`. */
  precision?: SnagAdRevenuePrecision | number;
  /** The ad network. Default `admob`. */
  network?: string;
  /** `rewarded`, `interstitial`, `banner`, `app_open`, `native`, `rewarded_interstitial`, or your own. */
  format: string;
  adUnitId?: string;
  /** Where in the app the ad was shown, e.g. `extra_life`. */
  placement?: string;
}

/** How a paywall was closed (`Snag.paywallClosed`). */
export type SnagPaywallOutcome = 'purchased' | 'dismissed' | 'restored';

/** Profile fields for `Snag.identify` and `Snag.setTraits`. */
export interface SnagTraits {
  email?: string;
  name?: string;
  phone?: string;
  avatarUrl?: string;
  /**
   * Custom attributes for segments and personalization, e.g. `{ plan: 'annual', streak: 41 }`. A `null` value
   * deletes the attribute.
   */
  attributes?: Record<string, SnagJSONValue>;
}

/** The current end user as Snag knows them. */
export interface SnagUser {
  /** Snag's id (`eu_…`). */
  id: string;
  /** Your user id, once `Snag.identify` has been called. */
  userId: string | null;
  anonymous: boolean;
  email: string | null;
  name: string | null;
  avatarUrl: string | null;
  attributes: Record<string, SnagJSONValue>;
  /**
   * Pass to the store when you sell so the purchase links to this user: StoreKit's `appAccountToken` on iOS,
   * `setObfuscatedAccountId` on Android.
   */
  appAccountToken: string | null;
}

/** Messenger appearance. Unset values fall back to the dashboard's theme. */
export interface SnagTheme {
  /** Brand color as hex: `#RRGGBB` or `#AARRGGBB`. */
  primary?: string;
  /** Text and icons on top of `primary`, as hex. Default white. */
  onPrimary?: string;
  /** Default 18. */
  cornerRadius?: number;
  /** Force light or dark. Unset follows the dashboard, then the app. */
  colorScheme?: 'light' | 'dark';
}

/**
 * How the cancel flow ended:
 * - `saved`: the user redeemed the retention offer.
 * - `paused`: the user chose to pause (call your own pause handling).
 * - `chatting`: the user went to talk to the team.
 * - `proceededToCancel`: the user still wants to cancel; Snag opened the store's subscription settings.
 * - `dismissed`: the user closed the flow without choosing.
 */
export type SnagCancelFlowResult = 'saved' | 'paused' | 'chatting' | 'proceededToCancel' | 'dismissed';

export type SnagNotificationKind = 'reply' | 'workflow' | 'broadcast' | 'test' | 'unknown';

/** A tapped Snag push notification. */
export interface SnagNotification {
  kind: SnagNotificationKind;
  deliveryId: string | null;
  /** For `reply`: the conversation to open. */
  conversationId: string | null;
  messageId: string | null;
  /** Deep link configured on the message, if any. */
  link: string | null;
  sourceId: string | null;
}

/** A retention offer configured in the dashboard. */
export interface SnagOffer {
  id: string;
  key: string;
  title: string;
  body: string;
  cta: string;
  /** Display price, e.g. "$34.99/yr". */
  price: string;
  /** Struck-through price, e.g. "$69.99". */
  was: string;
  productId: string;
  /** App Store Connect promotional offer id; empty for plain products. */
  iosOfferId: string;
  /** Google Play offer id; empty for the base plan. */
  androidOfferId: string;
  androidBasePlanId: string;
  offerType: string;
}

/** Apple's signature for a promotional offer (iOS only). */
export interface SnagOfferSignature {
  keyId: string;
  nonce: string;
  timestamp: number;
  /** Base64 DER ECDSA signature. */
  signature: string;
  offerId: string;
  productId: string;
}

/** Everything needed to buy an offer through your own purchase stack (see `Snag.setPurchaseHandler`). */
export interface SnagOfferPurchase {
  offer: SnagOffer;
  /** iOS: StoreKit `appAccountToken`. Android: Play `obfuscatedAccountId`. */
  accountToken: string | null;
  /** iOS promotional offers only. */
  signature: SnagOfferSignature | null;
}

/** Where an invite code came from (`Snag.referrals.claim`). */
export type SnagReferralClaimSource = 'manual' | 'link' | 'install_referrer';

/** One side of the referral program's reward, e.g. `{ kind: 'offer_code', label: '1 month free' }`. */
export interface SnagReferralRewardSummary {
  /** `none`, `offer_code`, `offer` or `custom` (unknown values are passed through). */
  kind: string;
  /** What the reward is, e.g. "1 month free". Empty when `kind` is `none`. */
  label: string;
}

/**
 * A reward the user earned: for joining with an invite (`role: 'invitee'`) or for inviting a friend
 * (`role: 'referrer'`). Pass it to `Snag.referrals.redeem` to hand it over.
 */
export interface SnagReferralReward {
  id: string;
  /** `invitee` or `referrer`. */
  role: string;
  /** `offer_code`, `offer` or `custom`. */
  kind: string;
  /** What the reward is, e.g. "1 month free". */
  label: string;
  /** `waiting_for_code`, `ready`, `delivered` or `redeemed`. */
  status: string;
  /** The store offer code (`offer_code`). */
  code: string | null;
  /** Opens the store's redeem page with `code` filled in (`offer_code`). */
  redeemUrl: string | null;
  /** The Snag offer to redeem (`offer`). */
  offerId: string | null;
  /** The value you set in the dashboard, passed as is (`custom`). */
  value: string | null;
  /** When the reward was earned, as an ISO 8601 string. */
  createdAt: string;
  /** True when `status` is `ready` or `delivered`. */
  isRedeemable: boolean;
}

/** The user's referral link, counts and rewards (`Snag.referrals.info`). */
export interface SnagReferralInfo {
  /** False when the referral program is off for this app. */
  enabled: boolean;
  /** The user's invite code. */
  code: string | null;
  /** The user's invite link, e.g. `https://snag.cx/r/AB12CD`. */
  url: string | null;
  /** The message `share()` shares (it contains the link). */
  shareText: string;
  inviteeReward: SnagReferralRewardSummary;
  referrerReward: SnagReferralRewardSummary;
  /** Friends who joined with this user's code. */
  invited: number;
  /** Of those, friends who qualified (e.g. subscribed), earning the referrer's reward. */
  qualified: number;
  /** The code this user joined with, if any. */
  referredBy: string | null;
  rewards: SnagReferralReward[];
}

/** The result of claiming an invite code. */
export interface SnagReferralClaimResult {
  /** `claimed`, `qualified` or `rejected`. */
  status: string;
  /** Why the code was rejected: `program_off`, `unknown_code`, `self`, `already_referred`, `not_new`, … */
  rejectReason: string | null;
  /** The invitee reward earned by claiming, if any. Hand it over with `Snag.referrals.redeem`. */
  reward: SnagReferralReward | null;
}

/**
 * The error a failed call rejects with. `code` is one of `not_configured`, `network`, `invalid_event_name`,
 * `decoding`, `unsupported`, `no_activity`, `unknown_reward`, or the API's own error code.
 */
export interface SnagError extends Error {
  code: string;
}

/** Removes a listener. */
export interface SnagSubscription {
  remove(): void;
}
