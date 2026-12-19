require 'json'

package = JSON.parse(File.read(File.join(__dir__, '..', 'package.json')))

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

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
  }

  # The bridge plus the native Snag iOS SDK's sources (a copy of ../../ios-sdk/Sources/Snag, refreshed by
  # scripts/sync-native.sh), compiled into one module. The iOS SDK ships as a Swift package, which CocoaPods
  # can't depend on.
  s.source_files = 'SnagModule.swift', 'Snag/**/*.swift'
  # Also the SDK's resources, which its sources load through `Bundle.module` (shimmed in SnagModule.swift).
  s.resource_bundles = { 'SnagPrivacy' => ['Snag/PrivacyInfo.xcprivacy', 'Snag/Resources/*.json'] }
  s.frameworks = 'StoreKit', 'UserNotifications', 'PhotosUI', 'SwiftUI'
  s.weak_frameworks = 'AdServices'
end
