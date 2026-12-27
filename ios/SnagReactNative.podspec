require 'json'

package = JSON.parse(File.read(File.join(__dir__, '..', 'package.json')))

# SnagAds (Meta/TikTok forwarding, backend docs/AD_ATTRIBUTION.md §9.3) is compiled in only when the app opts in:
# the Expo plugin option `ads: true` writes "snag.ads": "true" to ios/Podfile.properties.json. SNAG_ADS=1 also works.
podfile_properties = begin
  JSON.parse(File.read(File.join(Pod::Config.instance.installation_root, 'Podfile.properties.json')))
rescue StandardError
  {}
end
snag_ads = podfile_properties['snag.ads'] == 'true' || ENV['SNAG_ADS'] == '1'

Pod::Spec.new do |s|
  s.name           = 'SnagReactNative'
  s.version        = package['version']
  s.summary        = package['description']
  s.description    = package['description']
  s.license        = package['license']
  s.author         = 'Snag'
  s.homepage       = package['homepage']
  s.platforms      = { :ios => '16.4' }
  s.swift_version  = '5.9'
  s.source         = { git: '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'

  xcconfig = { 'DEFINES_MODULE' => 'YES' }
  xcconfig['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = '$(inherited) SNAG_ADS' if snag_ads
  s.pod_target_xcconfig = xcconfig

  # The bridge plus the native Snag iOS SDK's sources (a copy of ../../ios-sdk/Sources/Snag, refreshed by
  # scripts/sync-native.sh), compiled into one module. The iOS SDK ships as a Swift package, which CocoaPods
  # can't depend on.
  s.source_files = ['SnagModule.swift', 'Snag/**/*.swift'] + (snag_ads ? ['SnagAds/**/*.swift'] : [])
  # Also the SDK's resources, which its sources load through `Bundle.module` (shimmed in SnagModule.swift).
  bundles = { 'SnagPrivacy' => ['Snag/PrivacyInfo.xcprivacy', 'Snag/Resources/*.json'] }
  # SnagAds' own privacy manifest declares tracking, so it ships only with the option.
  bundles['SnagAdsPrivacy'] = ['SnagAds/PrivacyInfo.xcprivacy'] if snag_ads
  s.resource_bundles = bundles
  s.frameworks = ['StoreKit', 'UserNotifications', 'PhotosUI', 'SwiftUI'] + (snag_ads ? ['AdSupport'] : [])
  s.weak_frameworks = ['AdServices'] + (snag_ads ? ['AppTrackingTransparency'] : [])
end
