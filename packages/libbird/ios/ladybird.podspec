#
# ladybird.podspec (iOS)
#
# The engine, LadybirdKit.framework, is not this pod's: the app's Xcode project
# builds, links and embeds it (tool/setup_ios_project.rb), since CocoaPods can
# only link a framework that exists when pods are installed. See ../IOS_DESIGN.md.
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

  # Apps may declare extension points of their own, which the helpers are, from
  # iOS 26.
  s.platform      = :ios, '26.2'
  s.swift_version = '5.0'
  s.dependency 'Flutter'
  s.frameworks = 'CoreVideo', 'Foundation', 'IOSurface', 'QuartzCore', 'UIKit'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE'                    => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64',
    # The engine functions the plugin calls, found when the app loads: the app
    # links LadybirdKit, which may not be built when the plugin is.
    'OTHER_LDFLAGS'                     => '$(inherited) ' +
      %w[get_latest_pixel_buffer get_frame_generation set_frame_callback tick_ladybird]
        .map { |symbol| "-Wl,-U,_#{symbol}" }.join(' '),
  }
end
