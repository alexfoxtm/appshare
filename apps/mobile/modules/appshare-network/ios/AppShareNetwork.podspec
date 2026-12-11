Pod::Spec.new do |s|
  s.name = 'AppShareNetwork'
  s.version = '0.0.0'
  s.summary = 'AppShare embedded network bridge: engine calls, QR pairing and pinned session dial.'
  s.description = 'Owns the device key, paired Mac pins and QR redemption natively. Only start/status/login/stop/logout reach the engine. Dial and pairing secrets never cross JavaScript.'
  s.homepage = 'https://appshare.invalid'
  s.license = { :type => 'Apache-2.0' }
  s.author = { 'AppShare' => 'support@appshare.invalid' }
  s.platforms = { :ios => '17.0' }
  s.source = { :path => '.' }
  s.source_files = '*.swift'
  s.frameworks = 'Network', 'Security', 'CryptoKit', 'SwiftUI', 'AVFoundation', 'VisionKit'
  s.swift_version = '5.9'
  s.dependency 'ExpoModulesCore'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
  }
  # Provisioned out of band, never committed (see README "Artifact wiring"):
  #   ios/CAppShareNetwork.xcframework <- network-libs/apple/CAppShareNetwork.xcframework
  # Copy the hash-verified artifact before `pod install`; the Swift sources
  # compile without it via `canImport(CAppShareNetwork)` and report
  # `bridge-unavailable` until it is present.
  s.vendored_frameworks = 'CAppShareNetwork.xcframework'
  # provision-network-artifact.sh copies NetworkNotices.txt beside the
  # framework and verifies its pinned SHA-256. Bundle that exact notice when it
  # is present, so an unprovisioned build keeps working without the resource.
  network_notices = 'NetworkNotices.txt'
  if File.exist?(File.join(__dir__, network_notices))
    s.resources = network_notices
  end
end
