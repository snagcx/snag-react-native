import Snag, { useSnagUnreadCount, useSnagUser, type SnagCancelFlowResult } from '@snag/react-native';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useState } from 'react';
import { Button, Linking, Platform, ScrollView, StyleSheet, Text, View } from 'react-native';

// EXPO_PUBLIC_SNAG_APP_KEY=pk_… EXPO_PUBLIC_SNAG_API_URL=http://localhost:8010 npx expo run:ios
const APP_KEY = process.env.EXPO_PUBLIC_SNAG_APP_KEY ?? '';
const API_URL =
  process.env.EXPO_PUBLIC_SNAG_API_URL ?? (Platform.OS === 'android' ? 'http://10.0.2.2:8010' : 'http://localhost:8010');

export default function App() {
  const [status, setStatus] = useState('Not configured');
  const unread = useSnagUnreadCount();
  const user = useSnagUser();

  useEffect(() => {
    if (!APP_KEY) {
      setStatus('Set EXPO_PUBLIC_SNAG_APP_KEY to a pk_… key');
      return;
    }
    Snag.setOnDeepLink((url) => setStatus(`Deep link: ${url}`));
    Snag.setOnPaywallRequested((placement) => setStatus(`Paywall requested: ${placement ?? 'default'}`));
    Snag.referrals.setCustomRewardHandler((reward) => {
      setStatus(`Custom reward granted: ${reward.value}`);
      return true;
    });
    // Invite links (https://snag.cx/r/CODE, …?snag_ref=CODE) claim the code; snag://referrals opens the sheet.
    const linkSub = Linking.addEventListener('url', ({ url }) => Snag.referrals.handle(url));
    Snag.configure(APP_KEY, { apiUrl: API_URL, logLevel: 'debug' })
      .then(() => setStatus(`Configured (native SDK ${Snag.nativeSdkVersion()})`))
      .then(() => (process.env.EXPO_PUBLIC_SNAG_SMOKE ? smoke() : undefined))
      .then(() => Linking.getInitialURL())
      .then((url) => url && Snag.referrals.handle(url))
      .catch((e) => setStatus(`configure failed: ${e.code ?? ''} ${e.message}`));
    return () => linkSub.remove();
  }, []);

  const run = (label: string, f: () => Promise<unknown>) => () =>
    f()
      .then((r) => setStatus(`${label}: ${JSON.stringify(r ?? 'ok')}`))
      .catch((e) => setStatus(`${label} failed: ${e.code ?? ''} ${e.message}`));

  return (
    <ScrollView contentContainerStyle={styles.container}>
      <Text style={styles.title}>Snag React Native</Text>
      <Text style={styles.status}>{status}</Text>
      <Text>User: {user ? `${user.id}${user.userId ? ` (${user.userId})` : ' (anonymous)'}` : '—'}</Text>
      <Text>Unread: {unread}</Text>
      <View style={styles.buttons}>
        <Button
          title="Identify user_demo_1"
          onPress={run('identify', () => Snag.identify('user_demo_1', { traits: { name: 'Demo User', attributes: { plan: 'annual' } } }))}
        />
        <Button title="Track session_completed" onPress={() => { Snag.track('session_completed', { minutes: 10 }); setStatus('Tracked'); }} />
        <Button title="Flush events" onPress={run('flush', () => Snag.flush())} />
        <Button title="Open messenger" onPress={() => Snag.presentMessenger()} />
        <Button title="New conversation" onPress={() => Snag.presentMessenger({ startNewConversation: true })} />
        <Button title="Help center" onPress={() => Snag.presentHelpCenter()} />
        <Button title="Feedback" onPress={() => Snag.presentFeedback()} />
        <Button title="Cancel flow" onPress={run('cancel flow', (): Promise<SnagCancelFlowResult> => Snag.presentCancelFlow())} />
        <Button title="Check in-app messages" onPress={() => Snag.checkForInAppMessages()} />
        <Button title="Brand theme" onPress={() => { Snag.setTheme({ primary: '#4F46E5' }); setStatus('Theme set'); }} />
        <Button title="Invite friends" onPress={() => Snag.referrals.presentSheet()} />
        <Button title="Share invite link" onPress={() => Snag.referrals.share()} />
        <Button title="Referral info" onPress={run('referrals', () => Snag.referrals.info())} />
        <Button title="Log out" onPress={run('logout', () => Snag.logout())} />
      </View>
      <StatusBar style="auto" />
    </ScrollView>
  );
}

/**
 * EXPO_PUBLIC_SNAG_SMOKE=1 runs the calls without anyone tapping and logs `SMOKE <step>: <result>` to the Metro
 * console. Useful on a simulator you can't tap.
 */
async function smoke() {
  const step = async (name: string, f: () => unknown) => {
    try {
      console.log(`SMOKE ${name}: ${JSON.stringify((await f()) ?? 'ok')}`);
    } catch (e: any) {
      console.log(`SMOKE ${name}: FAILED ${e?.code ?? ''} ${e?.message ?? e}`);
    }
  };
  await step('isConfigured', () => Snag.isConfigured());
  await step('identify', async () => {
    const u = await Snag.identify('rn_smoke_user', { traits: { name: 'RN Smoke', attributes: { plan: 'annual', streak: 41, beta: true } } });
    return { userId: u.userId, anonymous: u.anonymous, attributes: u.attributes };
  });
  await step('setAttributes', async () => (await Snag.setAttributes({ streak: 42 })).attributes);
  await step('track', () => Snag.track('rn_smoke_event', { minutes: 10, ratio: 0.5, ok: true }));
  await step('flush', () => Snag.flush());
  await step('unreadCount', () => Snag.unreadCount());
  await step('appAccountToken', () => Snag.appAccountToken());
  await step('setTheme', () => Snag.setTheme({ primary: '#4F46E5' }));
  await step('handleNotification(non-Snag)', () => Snag.handleNotification({ foo: 'bar' }));
  await step('referrals.info', async () => {
    const info = await Snag.referrals.info();
    return { enabled: info.enabled, code: info.code, url: info.url, rewards: info.rewards.length };
  });
  await step('referrals.handle(non-referral)', () => Snag.referrals.handle('https://example.com/'));
  // A made-up Google Play token: use an app with no Google Play connection. On iOS nothing was bought, so this
  // answers `no_transaction`.
  await step('reportPurchase', () =>
    Snag.reportPurchase({ productId: 'stillwater.premium.monthly', purchaseToken: `rn-e2e-${Date.now()}`, orderId: 'GPA.RN-E2E' }),
  );
  await step('deleteUser', () => Snag.deleteUser());
  await step('logout', () => Snag.logout());
  await step('currentUser after logout', () => Snag.currentUser()?.anonymous);
  await step('presentMessenger', () => Snag.presentMessenger());
}

const styles = StyleSheet.create({
  container: { padding: 24, paddingTop: 72, gap: 8 },
  title: { fontSize: 22, fontWeight: '600' },
  status: { color: '#555', marginBottom: 8 },
  buttons: { gap: 4, marginTop: 12 },
});
