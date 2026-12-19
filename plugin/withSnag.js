// Expo config plugin: `"plugins": ["@snag/react-native"]` in app.json.
//
// Android: raises minSdkVersion to 26, the native Snag SDK's minimum (Expo's default is 24).
// iOS: nothing to change. Expo's deployment target already covers the SDK's iOS 15 minimum.
const { withGradleProperties } = require('expo/config-plugins');

const MIN_SDK = 26;

/** @param {import('expo/config-plugins').ExpoConfig} config */
function withSnag(config) {
  return withGradleProperties(config, (cfg) => {
    cfg.modResults = setMinSdk(cfg.modResults, MIN_SDK);
    return cfg;
  });
}

/** Sets `android.minSdkVersion` in gradle.properties, unless it's already at least `min`. */
function setMinSdk(properties, min) {
  const key = 'android.minSdkVersion';
  const existing = properties.find((p) => p.type === 'property' && p.key === key);
  if (existing) {
    if (!(Number(existing.value) >= min)) existing.value = String(min);
    return properties;
  }
  return [...properties, { type: 'property', key, value: String(min) }];
}

module.exports = withSnag;
module.exports.setMinSdk = setMinSdk;
