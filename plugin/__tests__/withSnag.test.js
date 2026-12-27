const { setMinSdk, setProperty, setPodfileAds } = require('../withSnag');

describe('setMinSdk', () => {
  it('adds the property when missing', () => {
    expect(setMinSdk([], 26)).toEqual([{ type: 'property', key: 'android.minSdkVersion', value: '26' }]);
  });

  it('raises a lower value', () => {
    const props = [{ type: 'property', key: 'android.minSdkVersion', value: '24' }];
    expect(setMinSdk(props, 26)[0].value).toBe('26');
  });

  it('keeps a higher value', () => {
    const props = [{ type: 'property', key: 'android.minSdkVersion', value: '28' }];
    expect(setMinSdk(props, 26)[0].value).toBe('28');
  });
});

describe('ads option', () => {
  it('writes snag.ads to gradle.properties and replaces an old value', () => {
    expect(setProperty([], 'snag.ads', 'true')).toEqual([{ type: 'property', key: 'snag.ads', value: 'true' }]);
    const props = [{ type: 'property', key: 'snag.ads', value: 'true' }];
    expect(setProperty(props, 'snag.ads', 'false')[0].value).toBe('false');
  });

  it('adds snag.ads to Podfile.properties.json only with the option', () => {
    expect(setPodfileAds({ 'expo.jsEngine': 'hermes' }, true)).toEqual({ 'expo.jsEngine': 'hermes', 'snag.ads': 'true' });
    expect(setPodfileAds({ 'snag.ads': 'true' }, false)).toEqual({});
  });
});
