Pod::Spec.new do |s|
  s.name           = 'TimerBeeps'
  s.version        = '1.0.0'
  s.summary        = 'Timer beeps played at given instants in the background (#715)'
  s.description    = 'Expo native module that plays the timer beep files at scheduled instants with AVAudioEngine, so the beeps continue while the app is in the background.'
  s.homepage       = 'https://github.com/nbstyle69/athlex-app'
  s.license        = 'MIT'
  s.author         = 'NBS'
  s.platform       = :ios, '15.1'
  s.source         = { git: '' }
  s.static_framework = true

  s.dependency 'ExpoModulesCore'

  s.source_files = '**/*.{h,m,swift}'
end
