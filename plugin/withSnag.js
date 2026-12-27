// Expo config plugin: `"plugins": ["@snag/react-native"]` in app.json.
//
// Android: raises minSdkVersion to 26, the native Snag SDK's minimum (Expo's default is 24).
// iOS: nothing to change. Expo's deployment target already covers the SDK's iOS 15 minimum.
//
// Option `ads: true` (`["@snag/react-native", { "ads": true }]`) builds SnagAds in, for forwarding to Meta
// (backend docs/AD_ATTRIBUTION.md §9.3): snag.ads=true in gradle.properties (adds cx.snag:snag-ads and the AD_ID
// permission) and "snag.ads": "true" in ios/Podfile.properties.json (SnagAds sources and privacy manifest).
const { withGradleProperties, withPodfileProperties } = require('expo/config-plugins');

const MIN_SDK = 26;

/** @param {import('expo/config-plugins').ExpoConfig} config */
function withSnag(config, options = {}) {
  const ads = Boolean(options && options.ads);
  config = withGradleProperties(config, (cfg) => {
    cfg.modResults = setProperty(setMinSdk(cfg.modResults, MIN_SDK), 'snag.ads', ads ? 'true' : 'false');
    return cfg;
  });
  return withPodfileProperties(config, (cfg) => {
    cfg.modResults = setPodfileAds(cfg.modResults, ads);
    return cfg;
  });
}

/** Sets a gradle.properties key, replacing any earlier value. */
function setProperty(properties, key, value) {
  const existing = properties.find((p) => p.type === 'property' && p.key === key);
  if (existing) {
    existing.value = value;
    return properties;
  }
  return [...properties, { type: 'property', key, value }];
}

/** Podfile.properties.json: "snag.ads" is "true" with the option; removed without it. */
function setPodfileAds(props, ads) {
  const out = { ...props };
  if (ads) out['snag.ads'] = 'true';
  else delete out['snag.ads'];
  return out;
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
module.exports.setProperty = setProperty;
module.exports.setPodfileAds = setPodfileAds;
