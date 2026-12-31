import { NativeModule, requireNativeModule } from 'expo';

import type {
  SnagAdRevenuePrecision,
  SnagAttributionProvider,
  SnagCancelFlowResult,
  SnagJSONValue,
  SnagLogLevel,
  SnagNotification,
  SnagOfferPurchase,
  SnagPaywallOutcome,
  SnagReferralClaimResult,
  SnagReferralClaimSource,
  SnagReferralInfo,
  SnagReferralReward,
  SnagUser,
} from './types';

/** Options as the native side takes them: every field filled in. */
export interface NativeOptions {
  apiUrl: string;
  flushIntervalSeconds: number;
  flushAt: number;
  maxQueuedEvents: number;
  logLevel: SnagLogLevel;
  observePurchases: boolean;
  collectAppleAdsAttribution: boolean;
  apnsSandbox: boolean | null;
  autoCapture: boolean;
  conversionValues: boolean;
  analyticsEnabled: boolean;
}

export interface NativeTraits {
  email: string | null;
  name: string | null;
  phone: string | null;
  avatarUrl: string | null;
  attributes: Record<string, SnagJSONValue> | null;
}

export interface NativeTheme {
  /** ARGB as an unsigned 32-bit integer, or null for the dashboard's color. */
  primary: number | null;
  onPrimary: number;
  cornerRadius: number;
  colorScheme: 'light' | 'dark' | null;
}

export type NativeEvents = {
  onUserChange(user: SnagUser): void;
  onUnreadCountChange(event: { count: number }): void;
  onNotificationOpened(notification: SnagNotification): void;
  onDeepLink(event: { url: string }): void;
  onPaywallRequested(event: { placement: string | null }): void;
  onPurchaseRequested(event: { requestId: string; purchase: SnagOfferPurchase }): void;
  onCustomRewardRequested(event: { requestId: string; reward: SnagReferralReward }): void;
  onFlagsChanged(event: { flags: Record<string, unknown> }): void;
};

export declare class SnagNativeModule extends NativeModule<NativeEvents> {
  configure(appKey: string, options: NativeOptions): Promise<void>;
  isConfigured(): boolean;
  nativeSdkVersion(): string;

  identify(userId: string, userHash: string | null, traits: NativeTraits | null): Promise<SnagUser>;
  setTraits(traits: NativeTraits): Promise<SnagUser>;
  logout(): Promise<void>;
  deleteUser(): Promise<void>;
  trackingAuthorizationDidChange(): void;
  setAnalyticsEnabled(enabled: boolean): void;
  isAnalyticsEnabled(): boolean;
  adsEnable(): Promise<void>;
  adsSetTrackingAllowed(allowed: boolean): Promise<void>;
  adsIsTrackingAllowed(): Promise<boolean>;
  currentUser(): SnagUser | null;
  appAccountToken(): string | null;

  track(name: string, properties: Record<string, SnagJSONValue>): void;
  flush(): Promise<void>;

  screen(name: string, properties: Record<string, SnagJSONValue>): void;
  onboardingStep(step: string, index: number): void;
  onboardingCompleted(): void;
  paywallViewed(paywall: string, placement: string | null): void;
  paywallClosed(
    paywall: string,
    outcome: SnagPaywallOutcome,
    productId: string | null,
    placement: string | null,
  ): void;
  purchaseRestored(productId: string | null): void;

  levelStarted(level: number): void;
  levelCompleted(level: number, score: number | null): void;
  levelFailed(level: number, reason: string | null): void;
  levelQuit(level: number): void;
  levelPaused(): void;
  levelResumed(): void;
  tutorialCompleted(seconds: number | null): void;

  setAttribution(data: Record<string, SnagJSONValue>, provider: SnagAttributionProvider): void;

  /** `value`: a plain decimal string in major units (JS already checked it's > 0). */
  trackAdRevenue(
    value: string,
    currency: string,
    precision: SnagAdRevenuePrecision,
    network: string,
    format: string,
    adUnitId: string | null,
    placement: string | null,
  ): void;

  flag(key: string, defaultValue: boolean): boolean;
  configString(key: string, defaultValue: string): string;
  configNumber(key: string, defaultValue: number): number;
  configBool(key: string, defaultValue: boolean): boolean;
  /** The cached JSON value, or null (or undefined) when the key isn't cached. */
  configJson(key: string): unknown;
  flagVariant(key: string): string | null;
  flags(): Record<string, unknown>;
  refreshFlags(): Promise<Record<string, unknown>>;

  setPushToken(token: string): void;
  handleNotification(data: Record<string, unknown>): Promise<boolean>;
  handleRemoteMessage(
    data: Record<string, unknown>,
    title: string | null,
    body: string | null,
    imageUrl: string | null,
  ): Promise<boolean>;
  setOpensMessengerForReplies(value: boolean): void;

  unreadCount(): number;
  setTheme(theme: NativeTheme): void;
  presentMessenger(conversationId: string | null, startNewConversation: boolean): Promise<void>;
  presentHelpCenter(): Promise<void>;
  presentArticle(id: string): Promise<void>;
  presentFeedback(): Promise<void>;
  presentCancelFlow(): Promise<SnagCancelFlowResult>;

  setInAppMessagesPaused(paused: boolean): Promise<void>;
  checkForInAppMessages(): Promise<void>;
  setHandlers(
    deepLink: boolean,
    paywall: boolean,
    notificationOpened: boolean,
    purchase: boolean,
    customReward: boolean,
  ): void;
  resolvePurchase(requestId: string, purchased: boolean, errorMessage: string | null): void;

  redeemOffer(idOrKey: string): Promise<boolean>;
  syncPurchases(): Promise<void>;
  reportPurchase(productId: string, purchaseToken: string | null, orderId: string | null): Promise<void>;

  referralInfo(): Promise<SnagReferralInfo>;
  claimReferral(code: string, source: SnagReferralClaimSource): Promise<SnagReferralClaimResult>;
  handleReferralUrl(url: string): boolean;
  shareReferral(): Promise<void>;
  presentReferralSheet(): Promise<void>;
  /** `granted`: JS's custom-reward handler already granted it (custom rewards only). */
  redeemReferralReward(reward: SnagReferralReward): Promise<boolean>;
  resolveCustomReward(requestId: string, granted: boolean): void;
  markReferralRewardShown(reward: SnagReferralReward): void;
}

export default requireNativeModule<SnagNativeModule>('Snag');
