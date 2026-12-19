#!/usr/bin/env bash
# Copies the native SDKs into this package, which serves them to apps until they're published:
#   ios/Snag/       ← ../ios-sdk/Sources/Snag (Swift sources, compiled into the SnagReactNative pod)
#   android/maven/  ← cx.snag:snag-android built from ../android-sdk
# With --check, only reports whether the iOS copy matches ../ios-sdk (used before packing).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
ios_src="$here/../ios-sdk/Sources/Snag"
ios_dst="$here/ios/Snag"

if [[ "${1:-}" == "--check" ]]; then
  if diff -r -x Snag.docc "$ios_src" "$ios_dst" >/dev/null; then
    echo "ios/Snag matches ios-sdk."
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
echo "Copied iOS SDK sources to ios/Snag."

as_jdk="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
[[ -z "${JAVA_HOME:-}" && -d "$as_jdk" ]] && export JAVA_HOME="$as_jdk"
(cd "$here/../android-sdk" && ./gradlew -q :snag:publishReleasePublicationToReactNativePackageRepository)
echo "Published cx.snag:snag-android to android/maven."
