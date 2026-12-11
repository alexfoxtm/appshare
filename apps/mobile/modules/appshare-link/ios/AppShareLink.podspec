Pod::Spec.new do |s|
  s.name = 'AppShareLink'
  s.version = '0.0.0'
  s.summary = 'AppShare link transport for the AppShare mobile client.'
  s.description = 'Authenticated TLS sessions to a paired Mac over the AppShare embedded bridge.'
  s.homepage = 'https://appshare.dev'
  s.license = { :type => 'Apache-2.0' }
  s.author = { 'AppShare' => 'support@appshare.dev' }
  s.platforms = { :ios => '17.0' }
  s.source = { :path => '.' }
  s.source_files = 'ios/**/*.swift'
  s.frameworks = 'Network', 'Security', 'CryptoKit'
  s.swift_version = '5.9'
  s.dependency 'ExpoModulesCore'
end
