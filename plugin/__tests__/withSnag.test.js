const { setMinSdk } = require('../withSnag');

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
