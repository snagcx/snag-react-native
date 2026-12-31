type Listener = (event: any) => void;

const listeners: Record<string, Listener[]> = {};

const mockNative = {
  configure: jest.fn(async () => {}),
  isConfigured: jest.fn(() => true),
  identify: jest.fn(async (id: string) => ({ id: 'eu_1', userId: id })),
  setTraits: jest.fn(async () => ({ id: 'eu_1' })),
  track: jest.fn(),
  setAnalyticsEnabled: jest.fn(),
  isAnalyticsEnabled: jest.fn(() => true),
  screen: jest.fn(),
  onboardingStep: jest.fn(),
  onboardingCompleted: jest.fn(),
  paywallViewed: jest.fn(),
  levelStarted: jest.fn(),
  levelCompleted: jest.fn(),
  levelFailed: jest.fn(),
  levelQuit: jest.fn(),
  levelPaused: jest.fn(),
  levelResumed: jest.fn(),
  tutorialCompleted: jest.fn(),
  paywallClosed: jest.fn(),
  purchaseRestored: jest.fn(),
  reportPurchase: jest.fn(async () => {}),
  setAttribution: jest.fn(),
  trackAdRevenue: jest.fn(),
  setPushToken: jest.fn(),
  handleNotification: jest.fn(async () => true),
  handleRemoteMessage: jest.fn(async () => true),
  setTheme: jest.fn(),
  presentMessenger: jest.fn(async () => {}),
  presentFeedback: jest.fn(async () => {}),
  setHandlers: jest.fn(),
  resolvePurchase: jest.fn(),
  referralInfo: jest.fn(async () => ({ rewards: [] as unknown[] })),
  claimReferral: jest.fn(async () => ({ status: 'claimed', rejectReason: null, reward: null })),
  handleReferralUrl: jest.fn((url: string) => url.includes('snag_ref=')),
  shareReferral: jest.fn(async () => {}),
  presentReferralSheet: jest.fn(async () => {}),
  redeemReferralReward: jest.fn(async (_reward: unknown) => true),
  resolveCustomReward: jest.fn((_requestId: string, _granted: boolean) => {}),
  markReferralRewardShown: jest.fn(),
  unreadCount: jest.fn(() => 3),
  flag: jest.fn((_key: string, d: boolean) => d),
  configString: jest.fn((_key: string, d: string) => d),
  configNumber: jest.fn((_key: string, d: number) => d),
  configBool: jest.fn((_key: string, d: boolean) => d),
  configJson: jest.fn((_key: string): unknown => null),
  flagVariant: jest.fn((_key: string): string | null => null),
  flags: jest.fn((): Record<string, unknown> => ({})),
  refreshFlags: jest.fn(async (): Promise<Record<string, unknown>> => ({ a: true })),
  addListener: jest.fn((name: string, fn: Listener) => {
    (listeners[name] ??= []).push(fn);
    return { remove: () => (listeners[name] = listeners[name].filter((l) => l !== fn)) };
  }),
};

// A getter, because the factory runs (on import) before `mockNative` is initialized.
jest.mock('../SnagNativeModule', () => ({
  __esModule: true,
  get default() {
    return mockNative;
  },
}));

import Snag, { adRevenueValue, parseColor } from '../index';

function emit(name: string, event: unknown) {
  (listeners[name] ?? []).forEach((l) => l(event));
}

const flushPromises = () => new Promise<void>((r) => setTimeout(r, 0));

beforeEach(() => {
  jest.clearAllMocks();
  Snag.setOnDeepLink(null);
  Snag.setOnPaywallRequested(null);
  Snag.setOnNotificationOpened(null);
  Snag.setPurchaseHandler(null);
  Snag.referrals.setCustomRewardHandler(null);
  jest.clearAllMocks();
});

describe('configure', () => {
  it('refuses secret keys without calling native', async () => {
    await expect(Snag.configure('sk_live_secret')).rejects.toThrow(/public SDK key/);
    expect(mockNative.configure).not.toHaveBeenCalled();
  });

  it('fills in default options and syncs handlers', async () => {
    await Snag.configure('pk_test_1', { apiUrl: 'http://localhost:8010', logLevel: 'debug' });
    expect(mockNative.configure).toHaveBeenCalledWith('pk_test_1', {
      apiUrl: 'http://localhost:8010',
      flushIntervalSeconds: 15,
      flushAt: 20,
      maxQueuedEvents: 1000,
      logLevel: 'debug',
      observePurchases: true,
      collectAppleAdsAttribution: true,
      apnsSandbox: null,
      autoCapture: true,
      conversionValues: true,
      analyticsEnabled: true,
    });
    expect(mockNative.setHandlers).toHaveBeenCalledWith(false, false, false, false, false);
  });

  it('passes autoCapture through', async () => {
    await Snag.configure('pk_test_1', { autoCapture: false });
    expect(mockNative.configure).toHaveBeenCalledWith('pk_test_1', expect.objectContaining({ autoCapture: false }));
  });
});

describe('analytics consent', () => {
  it('passes the starting choice to configure', async () => {
    await Snag.configure('pk_test_1', { analyticsEnabled: false });
    expect(mockNative.configure).toHaveBeenCalledWith('pk_test_1', expect.objectContaining({ analyticsEnabled: false }));
  });

  it('sets and reads the choice', () => {
    Snag.setAnalyticsEnabled(false);
    expect(mockNative.setAnalyticsEnabled).toHaveBeenCalledWith(false);
    mockNative.isAnalyticsEnabled.mockReturnValueOnce(false);
    expect(Snag.isAnalyticsEnabled()).toBe(false);
    expect(Snag.isAnalyticsEnabled()).toBe(true);
  });

  it('holds a choice made before configure finishes, in order with events', async () => {
    jest.resetModules();
    const Fresh = require('../index').default as typeof Snag;
    mockNative.isConfigured.mockReturnValue(false);
    mockNative.track.mockClear();
    mockNative.setAnalyticsEnabled.mockClear();
    Fresh.setAnalyticsEnabled(true);
    Fresh.track('after_consent');
    expect(Fresh.isAnalyticsEnabled()).toBe(false);
    expect(mockNative.setAnalyticsEnabled).not.toHaveBeenCalled();
    await Fresh.configure('pk_test_1', { analyticsEnabled: false });
    expect(mockNative.setAnalyticsEnabled).toHaveBeenCalledWith(true);
    expect(mockNative.setAnalyticsEnabled.mock.invocationCallOrder[0]).toBeLessThan(mockNative.track.mock.invocationCallOrder[0]);
    mockNative.isConfigured.mockReturnValue(true);
  });
});

describe('calls made before configure finishes', () => {
  it('wait, then run in order once configure has finished', async () => {
    jest.resetModules();
    const Fresh = require('../index').default as typeof Snag;
    mockNative.isConfigured.mockReturnValue(false);
    Fresh.screen('Home');
    Fresh.track('early', { n: 1 });
    Fresh.setPushToken('tok');
    expect(mockNative.screen).not.toHaveBeenCalled();
    expect(mockNative.track).not.toHaveBeenCalled();
    const configuring = Fresh.configure('pk_test_1', { conversionValues: false });
    expect(mockNative.track).not.toHaveBeenCalled();
    await configuring;
    expect(mockNative.configure).toHaveBeenCalledWith('pk_test_1', expect.objectContaining({ conversionValues: false }));
    expect(mockNative.screen).toHaveBeenCalledWith('Home', {});
    expect(mockNative.track).toHaveBeenCalledWith('early', { n: 1 });
    expect(mockNative.setPushToken).toHaveBeenCalledWith('tok');
    expect(mockNative.screen.mock.invocationCallOrder[0]).toBeLessThan(mockNative.track.mock.invocationCallOrder[0]);
    // Afterwards calls go straight through.
    Fresh.track('later');
    expect(mockNative.track).toHaveBeenCalledTimes(2);
    mockNative.isConfigured.mockReturnValue(true);
  });
});

describe('games', () => {
  it('forwards each call with nulls for missing options', () => {
    Snag.levelStarted(3);
    Snag.levelPaused();
    Snag.levelResumed();
    Snag.levelFailed(3, { reason: 'time_up' });
    Snag.levelFailed(3);
    Snag.levelCompleted(3, { score: 1200.4 });
    Snag.levelCompleted(3);
    Snag.levelQuit(4);
    Snag.tutorialCompleted({ seconds: 41.2 });
    Snag.tutorialCompleted();
    expect(mockNative.levelStarted.mock.calls).toEqual([[3]]);
    expect(mockNative.levelPaused).toHaveBeenCalledTimes(1);
    expect(mockNative.levelResumed).toHaveBeenCalledTimes(1);
    expect(mockNative.levelFailed.mock.calls).toEqual([[3, 'time_up'], [3, null]]);
    expect(mockNative.levelCompleted.mock.calls).toEqual([[3, 1200], [3, null]]);
    expect(mockNative.levelQuit.mock.calls).toEqual([[4]]);
    expect(mockNative.tutorialCompleted.mock.calls).toEqual([[41.2], [null]]);
  });
});

describe('product analytics', () => {
  it('forwards each call with nulls for missing options', () => {
    Snag.screen('Home');
    Snag.screen('Settings', { tab: 'billing' });
    Snag.onboardingStep('pick_goal', 2);
    Snag.onboardingCompleted();
    Snag.paywallViewed('main', { placement: 'onboarding' });
    Snag.paywallViewed('other');
    Snag.paywallClosed('main', 'purchased', { productId: 'pro_annual', placement: 'onboarding' });
    Snag.paywallClosed('other', 'dismissed');
    Snag.purchaseRestored({ productId: 'pro_annual' });
    Snag.purchaseRestored();
    expect(mockNative.screen.mock.calls).toEqual([
      ['Home', {}],
      ['Settings', { tab: 'billing' }],
    ]);
    expect(mockNative.onboardingStep).toHaveBeenCalledWith('pick_goal', 2);
    expect(mockNative.onboardingCompleted).toHaveBeenCalledTimes(1);
    expect(mockNative.paywallViewed.mock.calls).toEqual([
      ['main', 'onboarding'],
      ['other', null],
    ]);
    expect(mockNative.paywallClosed.mock.calls).toEqual([
      ['main', 'purchased', 'pro_annual', 'onboarding'],
      ['other', 'dismissed', null, null],
    ]);
    expect(mockNative.purchaseRestored.mock.calls).toEqual([['pro_annual'], [null]]);
  });

  it('never throws', () => {
    mockNative.screen.mockImplementationOnce(() => {
      throw new Error('not configured');
    });
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    expect(() => Snag.screen('Home')).not.toThrow();
    expect(warn).toHaveBeenCalledWith('[Snag]', 'not configured');
    warn.mockRestore();
  });
});

describe('ad revenue', () => {
  it('formats values as plain decimal strings', () => {
    expect(adRevenueValue(1234 / 1e6)).toBe('0.001234');
    expect(adRevenueValue(0.000012)).toBe('0.000012');
    expect(adRevenueValue(1.2e-7)).toBe('0.00000012');
    expect(adRevenueValue(2.5)).toBe('2.5');
    expect(adRevenueValue(3)).toBe('3');
    expect(adRevenueValue('0.000123000')).toBe('0.000123');
    expect(adRevenueValue('00.5')).toBe('0.5');
    expect(adRevenueValue(0)).toBeNull();
    expect(adRevenueValue(-1)).toBeNull();
    expect(adRevenueValue(NaN)).toBeNull();
    expect(adRevenueValue(1e-11)).toBeNull();
    expect(adRevenueValue('1e-5')).toBeNull();
    expect(adRevenueValue('0.000')).toBeNull();
  });

  it('forwards to native with defaults and AdMob precision mapped', () => {
    Snag.trackAdRevenue({ value: 0.001234, currency: 'usd', precision: 3, format: 'rewarded', adUnitId: 'ca-app-pub-1/2' });
    Snag.trackAdRevenue({
      value: '0.5',
      currency: 'EUR',
      precision: 'publisher_provided',
      network: 'applovin',
      format: 'banner',
      placement: 'home',
    });
    Snag.trackAdRevenue({ value: 0.01, currency: 'USD', format: 'interstitial', adUnitId: '' });
    expect(mockNative.trackAdRevenue.mock.calls).toEqual([
      ['0.001234', 'USD', 'precise', 'admob', 'rewarded', 'ca-app-pub-1/2', null],
      ['0.5', 'EUR', 'publisher_provided', 'applovin', 'banner', null, 'home'],
      ['0.01', 'USD', 'unknown', 'admob', 'interstitial', null, null],
    ]);
  });

  it('ignores a zero value or blank currency without throwing', () => {
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    expect(() => Snag.trackAdRevenue({ value: 0, currency: 'USD', format: 'banner' })).not.toThrow();
    expect(() => Snag.trackAdRevenue({ value: 0.1, currency: ' ', format: 'banner' })).not.toThrow();
    expect(() => Snag.trackAdRevenue(null as never)).not.toThrow();
    expect(mockNative.trackAdRevenue).not.toHaveBeenCalled();
    expect(warn).toHaveBeenCalledTimes(3);
    warn.mockRestore();
  });
});

describe('attribution', () => {
  it('forwards the payload and provider to native', () => {
    const data = { af_status: 'Non-organic', media_source: 'Facebook Ads', campaign_id: '123', is_first_launch: true };
    Snag.setAttribution(data, 'appsflyer');
    expect(mockNative.setAttribution).toHaveBeenCalledWith(data, 'appsflyer');
  });

  it('makes the payload JSON-safe', () => {
    const when = new Date('2026-01-02T03:04:05.000Z');
    Snag.setAttribution(
      { network: 'meta', at: when, skip: undefined, n: NaN, nested: { list: [1, undefined, when] }, fn: () => 1 },
      'custom',
    );
    const [sent, provider] = mockNative.setAttribution.mock.calls[0] as unknown as [Record<string, unknown>, string];
    expect(provider).toBe('custom');
    expect(sent).toEqual({
      network: 'meta',
      at: '2026-01-02T03:04:05.000Z',
      n: null,
      nested: { list: [1, null, '2026-01-02T03:04:05.000Z'] },
      fn: expect.any(String),
    });
    expect('skip' in sent).toBe(false);
  });

  it('ignores an unknown provider or a non-object payload without throwing', () => {
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    expect(() => Snag.setAttribution({ a: 1 }, 'kochava' as never)).not.toThrow();
    expect(() => Snag.setAttribution(null as never, 'adjust')).not.toThrow();
    expect(() => Snag.setAttribution([1, 2] as never, 'branch')).not.toThrow();
    expect(mockNative.setAttribution).not.toHaveBeenCalled();
    expect(warn).toHaveBeenCalledTimes(3);
    warn.mockRestore();
  });

  it('swallows native errors', () => {
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    mockNative.setAttribution.mockImplementationOnce(() => {
      throw new Error('boom');
    });
    expect(() => Snag.setAttribution({ network: 'tiktok' }, 'custom')).not.toThrow();
    expect(warn).toHaveBeenCalledWith('[Snag]', 'boom');
    warn.mockRestore();
  });
});

describe('identity', () => {
  it('passes traits with nulls for missing fields', async () => {
    await Snag.identify('user_1', { userHash: 'h', traits: { email: 'a@b.c', attributes: { plan: 'pro' } } });
    expect(mockNative.identify).toHaveBeenCalledWith('user_1', 'h', {
      email: 'a@b.c',
      name: null,
      phone: null,
      avatarUrl: null,
      attributes: { plan: 'pro' },
    });
  });

  it('identify without options sends nulls', async () => {
    await Snag.identify('user_2');
    expect(mockNative.identify).toHaveBeenCalledWith('user_2', null, null);
  });

  it('setAttributes goes through setTraits', async () => {
    await Snag.setAttributes({ streak: 4, old: null });
    expect(mockNative.setTraits).toHaveBeenCalledWith(expect.objectContaining({ attributes: { streak: 4, old: null } }));
  });
});

describe('fire-and-forget calls', () => {
  it('track never throws', () => {
    mockNative.track.mockImplementationOnce(() => {
      throw new Error('invalid_event_name');
    });
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    expect(() => Snag.track('snag_reserved')).not.toThrow();
    expect(warn).toHaveBeenCalled();
    warn.mockRestore();
  });

  it('presentMessenger swallows rejections', async () => {
    mockNative.presentMessenger.mockRejectedValueOnce(new Error('boom'));
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    Snag.presentMessenger({ conversationId: 'cv_1' });
    await flushPromises();
    expect(mockNative.presentMessenger).toHaveBeenCalledWith('cv_1', false);
    expect(warn).toHaveBeenCalledWith('[Snag]', 'boom');
    warn.mockRestore();
  });

  it('presentFeedback calls native and swallows rejections', async () => {
    expect(Snag.presentFeedback()).toBeUndefined();
    await flushPromises();
    expect(mockNative.presentFeedback).toHaveBeenCalledTimes(1);
    expect(mockNative.presentFeedback).toHaveBeenCalledWith();

    mockNative.presentFeedback.mockRejectedValueOnce(new Error('boom'));
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    expect(() => Snag.presentFeedback()).not.toThrow();
    await flushPromises();
    expect(warn).toHaveBeenCalledWith('[Snag]', 'boom');
    warn.mockRestore();
  });
});

describe('push', () => {
  it('ignores payloads that are not Snag\'s', async () => {
    expect(await Snag.handleNotification({ foo: 'bar' })).toBe(false);
    expect(await Snag.handleNotification(null)).toBe(false);
    expect(await Snag.handleRemoteMessage({ foo: 'bar' })).toBe(false);
    expect(mockNative.handleNotification).not.toHaveBeenCalled();
    expect(mockNative.handleRemoteMessage).not.toHaveBeenCalled();
  });

  it('forwards Snag payloads', async () => {
    expect(await Snag.handleNotification({ snag: '{"kind":"reply"}' })).toBe(true);
    await Snag.handleRemoteMessage({ snag: '{}' }, { title: 'Hi' });
    expect(mockNative.handleRemoteMessage).toHaveBeenCalledWith({ snag: '{}' }, 'Hi', null, null);
  });
});

describe('theme', () => {
  it('parses hex colors to ARGB', () => {
    expect(parseColor('#4F46E5')).toBe(0xff4f46e5);
    expect(parseColor('804F46E5')).toBe(0x804f46e5);
    expect(() => parseColor('red')).toThrow(/isn't a color/);
  });

  it('sends defaults', () => {
    Snag.setTheme({ primary: '#000000' });
    expect(mockNative.setTheme).toHaveBeenCalledWith({
      primary: 0xff000000,
      onPrimary: 0xffffffff,
      cornerRadius: 18,
      colorScheme: null,
    });
  });
});

describe('handlers', () => {
  it('tells native which handlers are set and routes events', () => {
    const onLink = jest.fn();
    const onPaywall = jest.fn();
    Snag.setOnDeepLink(onLink);
    expect(mockNative.setHandlers).toHaveBeenLastCalledWith(true, false, false, false, false);
    Snag.setOnPaywallRequested(onPaywall);
    expect(mockNative.setHandlers).toHaveBeenLastCalledWith(true, true, false, false, false);

    emit('onDeepLink', { url: 'app://offer' });
    emit('onPaywallRequested', { placement: null });
    expect(onLink).toHaveBeenCalledWith('app://offer');
    expect(onPaywall).toHaveBeenCalledWith(null);
  });

  it('answers purchase requests with the handler\'s result', async () => {
    Snag.setPurchaseHandler(async (p) => p.offer.productId === 'annual');
    emit('onPurchaseRequested', { requestId: 'r1', purchase: { offer: { productId: 'annual' } } });
    await flushPromises();
    expect(mockNative.resolvePurchase).toHaveBeenCalledWith('r1', true, null);
  });

  it('reports a throwing purchase handler as an error', async () => {
    Snag.setPurchaseHandler(async () => {
      throw new Error('card declined');
    });
    emit('onPurchaseRequested', { requestId: 'r2', purchase: { offer: {} } });
    await flushPromises();
    expect(mockNative.resolvePurchase).toHaveBeenCalledWith('r2', false, 'card declined');
  });

  it('answers false when no purchase handler is set', async () => {
    emit('onPurchaseRequested', { requestId: 'r3', purchase: { offer: {} } });
    await flushPromises();
    expect(mockNative.resolvePurchase).toHaveBeenCalledWith('r3', false, null);
  });

  it('unread listener unwraps the count', () => {
    const fn = jest.fn();
    const sub = Snag.addUnreadCountListener(fn);
    emit('onUnreadCountChange', { count: 7 });
    sub.remove();
    emit('onUnreadCountChange', { count: 8 });
    expect(fn).toHaveBeenCalledTimes(1);
    expect(fn).toHaveBeenCalledWith(7);
  });
});

describe('referrals', () => {
  const reward = {
    id: 'rwd_1',
    role: 'invitee',
    kind: 'custom',
    label: '100 coins',
    status: 'ready',
    code: null,
    redeemUrl: null,
    offerId: null,
    value: 'coins:100',
    createdAt: '2026-12-16T10:00:00.000Z',
    isRedeemable: true,
  };

  it('claims with the manual source by default and checks the source', async () => {
    await Snag.referrals.claim('ab12cd');
    expect(mockNative.claimReferral).toHaveBeenCalledWith('ab12cd', 'manual');
    await Snag.referrals.claim('AB12CD', 'install_referrer');
    expect(mockNative.claimReferral).toHaveBeenLastCalledWith('AB12CD', 'install_referrer');
    await expect(Snag.referrals.claim('AB12CD', 'email' as never)).rejects.toThrow(/unknown source/);
  });

  it('handles links synchronously', () => {
    expect(Snag.referrals.handle('myapp://referral?snag_ref=AB12CD')).toBe(true);
    expect(Snag.referrals.handle('myapp://settings')).toBe(false);
    mockNative.handleReferralUrl.mockImplementationOnce(() => {
      throw new Error('boom');
    });
    expect(Snag.referrals.handle('myapp://x')).toBe(false);
  });

  it('redeems non-custom rewards natively', async () => {
    const offer = { ...reward, kind: 'offer_code', redeemUrl: 'https://apps.apple.com/redeem?code=X' };
    await expect(Snag.referrals.redeem(offer)).resolves.toBe(true);
    expect(mockNative.redeemReferralReward).toHaveBeenCalledWith(offer);
  });

  /**
   * The native SDK: reserves the reward, asks JS to grant it, and resolves with JS's answer. (Other tests load
   * fresh copies of the module, whose listeners have no handler and answer false at once; the last answer is ours.)
   */
  const nativeAsksJs = (requestId: string) =>
    mockNative.redeemReferralReward.mockImplementationOnce(async (r: unknown) => {
      emit('onCustomRewardRequested', { requestId, reward: r });
      await flushPromises();
      const answers = mockNative.resolveCustomReward.mock.calls.filter(([id]) => id === requestId);
      return answers[answers.length - 1]?.[1] === true;
    });

  it('lets the native SDK reserve a custom reward, then answers it from the JS handler', async () => {
    const handler = jest.fn(async () => true);
    Snag.referrals.setCustomRewardHandler(handler);
    expect(mockNative.setHandlers).toHaveBeenLastCalledWith(false, false, false, false, true);
    nativeAsksJs('req_1');
    await expect(Snag.referrals.redeem(reward)).resolves.toBe(true);
    expect(mockNative.redeemReferralReward).toHaveBeenCalledWith(reward);
    expect(handler).toHaveBeenCalledTimes(1);
    expect(handler).toHaveBeenCalledWith(reward);
    expect(mockNative.resolveCustomReward).toHaveBeenCalledWith('req_1', true);
  });

  it('does not run the handler when the native SDK could not reserve the reward', async () => {
    const handler = jest.fn(async () => true);
    Snag.referrals.setCustomRewardHandler(handler);
    // Already redeemed, or being granted by another tap or device: native answers false without asking JS.
    mockNative.redeemReferralReward.mockResolvedValueOnce(false);
    await expect(Snag.referrals.redeem(reward)).resolves.toBe(false);
    expect(handler).not.toHaveBeenCalled();
  });

  it('does nothing for a custom reward without a handler, or one that is not ready', async () => {
    await expect(Snag.referrals.redeem(reward)).resolves.toBe(false);
    Snag.referrals.setCustomRewardHandler(() => true);
    await expect(Snag.referrals.redeem({ ...reward, status: 'waiting_for_code' })).resolves.toBe(false);
    expect(mockNative.redeemReferralReward).not.toHaveBeenCalled();
  });

  it('answers "not granted" when the handler declines, and rejects when it throws', async () => {
    const handler = jest.fn<Promise<boolean>, []>().mockResolvedValueOnce(false).mockRejectedValueOnce(new Error('offline')).mockResolvedValueOnce(true);
    Snag.referrals.setCustomRewardHandler(handler);
    nativeAsksJs('req_a');
    await expect(Snag.referrals.redeem(reward)).resolves.toBe(false);
    expect(mockNative.resolveCustomReward).toHaveBeenLastCalledWith('req_a', false);
    nativeAsksJs('req_b');
    await expect(Snag.referrals.redeem(reward)).rejects.toThrow('offline');
    expect(mockNative.resolveCustomReward).toHaveBeenLastCalledWith('req_b', false);
    nativeAsksJs('req_c');
    await expect(Snag.referrals.redeem(reward)).resolves.toBe(true);
    expect(mockNative.resolveCustomReward).toHaveBeenLastCalledWith('req_c', true);
  });

  it('answers the native referral sheet, with or without a handler', async () => {
    const fromSheet = { ...reward, id: 'rwd_sheet' };
    Snag.referrals.setCustomRewardHandler(async (r) => r.value === 'coins:100');
    emit('onCustomRewardRequested', { requestId: 'req_s1', reward: fromSheet });
    await flushPromises();
    expect(mockNative.resolveCustomReward).toHaveBeenLastCalledWith('req_s1', true);
    Snag.referrals.setCustomRewardHandler(null);
    emit('onCustomRewardRequested', { requestId: 'req_s2', reward: fromSheet });
    await flushPromises();
    expect(mockNative.resolveCustomReward).toHaveBeenLastCalledWith('req_s2', false);
  });

  it('looks rewards up by id', async () => {
    mockNative.referralInfo.mockResolvedValueOnce({ rewards: [reward] });
    Snag.referrals.setCustomRewardHandler(() => true);
    await expect(Snag.referrals.redeem('rwd_1')).resolves.toBe(true);
    mockNative.referralInfo.mockResolvedValueOnce({ rewards: [] });
    await expect(Snag.referrals.redeem('rwd_2')).rejects.toMatchObject({ code: 'unknown_reward' });
  });

  it('marks rewards shown by object or id', async () => {
    Snag.referrals.markShown(reward);
    await flushPromises();
    expect(mockNative.markReferralRewardShown).toHaveBeenCalledWith(reward);
  });

  it('share and presentSheet are fire-and-forget', async () => {
    mockNative.shareReferral.mockRejectedValueOnce(new Error('no_activity'));
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    expect(() => Snag.referrals.share()).not.toThrow();
    Snag.referrals.presentSheet();
    await flushPromises();
    expect(mockNative.presentReferralSheet).toHaveBeenCalled();
    warn.mockRestore();
  });
});

describe('feature flags and remote config', () => {
  it('reads a flag synchronously with its default', () => {
    mockNative.flag.mockReturnValueOnce(true);
    expect(Snag.flag('new_onboarding', false)).toBe(true);
    expect(mockNative.flag).toHaveBeenCalledWith('new_onboarding', false);
  });

  it('picks the native config call from the type of the default', () => {
    mockNative.configString.mockReturnValueOnce('Start your free week');
    expect(Snag.config('paywall_copy', 'Start your free trial')).toBe('Start your free week');
    expect(mockNative.configString).toHaveBeenCalledWith('paywall_copy', 'Start your free trial');

    mockNative.configNumber.mockReturnValueOnce(5);
    expect(Snag.config('free_lessons', 3)).toBe(5);
    expect(mockNative.configNumber).toHaveBeenCalledWith('free_lessons', 3);

    mockNative.configNumber.mockReturnValueOnce(0.25);
    expect(Snag.config('discount', 0)).toBe(0.25);

    mockNative.configBool.mockReturnValueOnce(true);
    expect(Snag.config('show_banner', false)).toBe(true);
    expect(mockNative.configBool).toHaveBeenCalledWith('show_banner', false);

    expect(mockNative.configJson).not.toHaveBeenCalled();
    expect(mockNative.flag).not.toHaveBeenCalled();
  });

  it('returns JSON config without a default, and undefined when the key is missing', () => {
    mockNative.configJson.mockReturnValueOnce({ plans: ['monthly', 'annual'] });
    expect(Snag.config('paywall_plans')).toEqual({ plans: ['monthly', 'annual'] });
    expect(mockNative.configJson).toHaveBeenCalledWith('paywall_plans');

    mockNative.configJson.mockReturnValueOnce(null);
    expect(Snag.config('missing')).toBeUndefined();
    mockNative.configJson.mockReturnValueOnce(undefined);
    expect(Snag.config('missing')).toBeUndefined();
  });

  it('never throws from reads: native errors give the default', () => {
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    mockNative.configNumber.mockImplementationOnce(() => {
      throw new Error('boom');
    });
    expect(Snag.config('free_lessons', 3)).toBe(3);
    mockNative.flag.mockImplementationOnce(() => {
      throw new Error('boom');
    });
    expect(Snag.flag('x', true)).toBe(true);
    mockNative.configJson.mockImplementationOnce(() => {
      throw new Error('boom');
    });
    expect(Snag.config('x')).toBeUndefined();
    warn.mockRestore();
  });

  it('returns the variant, or null', () => {
    mockNative.flagVariant.mockReturnValueOnce('v2');
    expect(Snag.flagVariant('paywall_copy')).toBe('v2');
    expect(Snag.flagVariant('missing')).toBeNull();
  });

  it('returns every value', () => {
    mockNative.flags.mockReturnValueOnce({ new_onboarding: true, free_lessons: 3 });
    expect(Snag.flags()).toEqual({ new_onboarding: true, free_lessons: 3 });
  });

  it('refreshes asynchronously', async () => {
    await expect(Snag.refreshFlags()).resolves.toEqual({ a: true });
    expect(mockNative.refreshFlags).toHaveBeenCalledTimes(1);
  });

  it('adds and removes flags listeners', () => {
    const a = jest.fn();
    const b = jest.fn();
    const subA = Snag.addFlagsListener(a);
    const subB = Snag.addFlagsListener(b);
    expect(mockNative.addListener).toHaveBeenCalledWith('onFlagsChanged', expect.any(Function));

    emit('onFlagsChanged', { flags: { new_onboarding: true } });
    expect(a).toHaveBeenCalledWith({ new_onboarding: true });
    expect(b).toHaveBeenCalledWith({ new_onboarding: true });

    subA.remove();
    emit('onFlagsChanged', { flags: { new_onboarding: false } });
    expect(a).toHaveBeenCalledTimes(1);
    expect(b).toHaveBeenLastCalledWith({ new_onboarding: false });

    subB.remove();
    emit('onFlagsChanged', { flags: {} });
    expect(b).toHaveBeenCalledTimes(2);
  });
});

describe('reportPurchase', () => {
  it('passes the product and the Google Play details through', async () => {
    await Snag.reportPurchase({ productId: 'pro_annual', purchaseToken: 'tok_1', orderId: 'GPA.1' });
    expect(mockNative.reportPurchase).toHaveBeenLastCalledWith('pro_annual', 'tok_1', 'GPA.1');
  });

  it('needs only the product on iOS', async () => {
    await Snag.reportPurchase({ productId: 'pro_annual' });
    expect(mockNative.reportPurchase).toHaveBeenLastCalledWith('pro_annual', null, null);
  });

  it('rejects when the purchase could not be reported', async () => {
    mockNative.reportPurchase.mockRejectedValueOnce(new Error('network'));
    await expect(Snag.reportPurchase({ productId: 'pro_annual', purchaseToken: 'tok_1' })).rejects.toThrow('network');
  });
});
