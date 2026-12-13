Pod::Spec.new do |s|
  s.name           = 'AppShareMirror'
  s.version        = '0.0.0'
  s.summary        = 'Shared-window mirror module: one contract for iPhone and iPad.'
  s.description    = 'Draws the shared Mac picture and owns the pinch zoom. No marketing version.'
  s.author         = 'AppShare'
  s.homepage       = 'https://appshare.invalid'
  s.platforms      = {
    :ios => '18.0',
  }
  s.source         = { :path => '.' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'
  s.dependency 'AppShareNetwork'
  s.dependency 'T3TerminalNative'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
  }
  s.source_files = '**/*.{h,m,mm,swift,hpp,cpp}'
end
