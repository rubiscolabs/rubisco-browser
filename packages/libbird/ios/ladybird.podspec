#
# ladybird.podspec (iOS)
#
# The engine is built beforehand, by tool/build_ios.sh, into
# LadybirdKit.xcframework here. See ../IOS_DESIGN.md for how it all fits.
#
Pod::Spec.new do |s|
  s.name             = 'ladybird'
  s.version          = '0.0.1'
  s.summary          = 'Ladybird interface for Flutter.'
  s.homepage         = 'https://github.com/rubiscolabs/rubisco-browser'
  s.license          = { :type => 'BSD', :file => '../LICENSE' }
  s.author           = { 'Eric Apostal' => 'eric@rubiscoapp.com' }
  s.source           = { :git => 'https://github.com/rubiscolabs/rubisco-browser.git', :tag => s.version.to_s }

  s.source_files        = 'Classes/**/*'
  s.public_header_files = 'Classes/**/*.h'
  s.vendored_frameworks = 'LadybirdKit.xcframework'

  # Apps may declare extension points of their own, which the helpers are, from
  # iOS 26.
  s.platform      = :ios, '26.2'
  s.swift_version = '5.0'
  s.dependency 'Flutter'
  s.frameworks = 'CoreVideo', 'Foundation', 'IOSurface', 'QuartzCore', 'UIKit'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE'                    => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64',
    # The plugin calls the engine, and CocoaPods links a vendored framework into
    # the app but not into the plugin's own framework.
    'OTHER_LDFLAGS'                     => '$(inherited) -framework "LadybirdKit"',
  }
end
