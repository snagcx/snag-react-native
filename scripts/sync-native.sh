#!/usr/bin/env bash
# Copies the native SDKs into this package, which serves them to apps until they're published:
#   ios/Snag/       ← ../ios-sdk/Sources/Snag (Swift sources, compiled into the SnagReactNative pod)
#   ios/SnagAds/    ← ../ios-sdk/Sources/SnagAds, compiled in only with the plugin's `ads` option. Everything is one
#                     module here, so `import Snag` lines go and SnagAds' own `Log` becomes `SnagAdsLog`.
#   android/maven/  ← cx.snag:snag-android built from ../android-sdk
# With --check, only reports whether the iOS copy matches ../ios-sdk (used before packing).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
ios_src="$here/../ios-sdk/Sources/Snag"
ios_dst="$here/ios/Snag"
ads_src="$here/../ios-sdk/Sources/SnagAds"
ads_dst="$here/ios/SnagAds"

# The SnagAds copy, transformed for single-module compilation (into the directory given).
copy_ads() {
  local out="$1"
  mkdir -p "$out"
  cp "$ads_src/PrivacyInfo.xcprivacy" "$out/"
  for f in "$ads_src"/*.swift; do
    sed -E -e '/^(@_spi\(SnagAds\) )?import Snag$/d' -e 's/(^|[^A-Za-z0-9_])Log\./\1SnagAdsLog./g' -e 's/^enum Log \{/enum SnagAdsLog {/' \
      "$f" > "$out/$(basename "$f")"
  done
}

if [[ "${1:-}" == "--check" ]]; then
  tmp="$(mktemp -d)"; copy_ads "$tmp"
  if diff -r -x Snag.docc "$ios_src" "$ios_dst" >/dev/null && diff -r "$tmp" "$ads_dst" >/dev/null; then
    rm -rf "$tmp"
    echo "ios/Snag and ios/SnagAds match ios-sdk."
  else
    echo "ios/Snag is out of date. Run: npm run sync-native" >&2
    exit 1
  fi
  [[ -f "$here/android/maven/cx/snag/snag-android/maven-metadata.xml" ]] || { echo "android/maven is missing. Run: npm run sync-native" >&2; exit 1; }
  exit 0
fi

rm -rf "$ios_dst"
mkdir -p "$ios_dst"
rsync -a --exclude Snag.docc "$ios_src/" "$ios_dst/"
rm -rf "$ads_dst"; copy_ads "$ads_dst"
echo "Copied iOS SDK sources to ios/Snag and ios/SnagAds."

as_jdk="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
[[ -z "${JAVA_HOME:-}" && -d "$as_jdk" ]] && export JAVA_HOME="$as_jdk"
(cd "$here/../android-sdk" && ./gradlew -q :snag:publishReleasePublicationToReactNativePackageRepository \
  :snag-ads:publishReleasePublicationToReactNativePackageRepository)
echo "Published cx.snag:snag-android and cx.snag:snag-ads to android/maven."
