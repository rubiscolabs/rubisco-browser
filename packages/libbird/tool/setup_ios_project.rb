#!/usr/bin/env ruby
# frozen_string_literal: true

# Adds what the engine needs to a Flutter app's ios/Runner.xcodeproj: the helper
# extensions, the code that starts them, and the settings both depend on. Safe to
# run again.
#
#   ruby packages/libbird/tool/setup_ios_project.rb
#
# Needs the xcodeproj gem, which CocoaPods brings.

require 'xcodeproj'
require 'fileutils'

repository = File.expand_path('../../..', __dir__)
ios = File.join(repository, 'ios')
project = Xcodeproj::Project.open(File.join(ios, 'Runner.xcodeproj'))

BUNDLE_IDENTIFIER = 'dev.rubiscolabs.browser'
DEPLOYMENT_TARGET = '26.2'
LIBBIRD = '../packages/libbird/ios'

# Each target's name, which ends its bundle identifier, and the helper it runs.
HELPERS = {
  'LadybirdWebContent' => 'ladybird-render',
  'LadybirdCompositor' => 'ladybird-gpu',
  'LadybirdRequestServer' => 'ladybird-net',
  'LadybirdImageDecoder' => 'ladybird-image'
}.freeze

runner = project.targets.find { |target| target.name == 'Runner' } or abort 'No Runner target'

project.build_configurations.each do |configuration|
  configuration.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
end

project.targets.each do |target|
  target.build_configurations.each do |configuration|
    settings = configuration.build_settings
    case target.name
    when 'Runner' then settings['PRODUCT_BUNDLE_IDENTIFIER'] = BUNDLE_IDENTIFIER
    when 'RunnerTests' then settings['PRODUCT_BUNDLE_IDENTIFIER'] = "#{BUNDLE_IDENTIFIER}.RunnerTests"
    end
  end
end

# The team the app is signed with, which its extensions are signed with too.
team = runner.build_configurations.to_a.map { |c| c.build_settings['DEVELOPMENT_TEAM'] }.compact.first

def file_in(group, path)
  group.files.find { |file| file.path == path } || group.new_reference(path)
end

shared = project.main_group.find_subpath('Ladybird', true)
shared.set_source_tree('<group>')

# What this script added when the helpers were ExtensionFoundation extensions,
# and the memory test that showed what to do instead.
def drop_file(project, path_end)
  project.files.select { |file| file.path&.end_with?(path_end) }.each do |file|
    project.targets.each do |target|
      target.source_build_phase.remove_file_reference(file)
    end
    file.remove_from_project
  end
end

drop_file(project, 'App/LadybirdHelperHost.swift')
drop_file(project, 'Extension/LadybirdHelperExtension.swift')
drop_file(project, 'Spike/SpikeHost.m')
drop_file(project, 'Spike/SpikeExtension.m')
drop_file(project, 'Spike/Info.plist')
HELPERS.each_key { |name| drop_file(project, "#{name}.swift") }
if (spike = project.targets.find { |target| target.name == 'LadybirdSpike' })
  runner.dependencies.select { |d| d.target == spike }.each(&:remove_from_project)
  product = spike.product_reference
  spike.build_configuration_list.build_configurations.each(&:remove_from_project)
  spike.build_configuration_list.remove_from_project
  spike.build_phases.each(&:remove_from_project)
  spike.remove_from_project
  product&.remove_from_project
end
project.main_group.find_subpath('LadybirdSpike', false)&.remove_from_project
runner.copy_files_build_phases
      .select { |p| ['Embed Spike Extension', 'Embed ExtensionKit Extensions'].include?(p.name) }
      .each do |phase|
  runner.build_phases.delete(phase)
  phase.remove_from_project
end
runner.build_configurations.each do |configuration|
  configuration.build_settings.delete('EX_ENABLE_EXTENSION_POINT_GENERATION')
end

# The app: what launches the extensions.
host = file_in(shared, "#{LIBBIRD}/App/LadybirdHelperHost.m")
runner.source_build_phase.add_file_reference(host, true)

drop_file(project, 'LadybirdKit.xcframework')
project.targets.each { |t| t.frameworks_build_phase&.files&.select { |f| f.file_ref.nil? }&.each(&:remove_from_project) if t.respond_to?(:frameworks_build_phase) }

# The engine, built by a target of its own before anything that links it.
framework = file_in(shared, "#{LIBBIRD}/LadybirdKit.framework")
framework.last_known_file_type = 'wrapper.framework'
engine = project.targets.find { |target| target.name == 'LadybirdEngine' }
engine ||= project.new_aggregate_target('LadybirdEngine', [], :ios, DEPLOYMENT_TARGET)
engine.build_configurations.each do |configuration|
  settings = configuration.build_settings
  settings['SDKROOT'] = 'iphoneos'
  settings['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
  settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'NO'
end
script = engine.shell_script_build_phases.find { |phase| phase.name == 'Build Ladybird Engine' }
script ||= engine.new_shell_script_build_phase('Build Ladybird Engine')
script.shell_script = "bash \"$SRCROOT/#{LIBBIRD.sub('/ios', '')}/tool/xcode_ios_engine.sh\"\n"
# It decides for itself what is out of date. The output is what tells Xcode to
# wait for it.
script.always_out_of_date = '1'
script.output_paths = ["$(SRCROOT)/#{LIBBIRD}/LadybirdKit.framework/LadybirdKit"]

def link_engine(target, framework)
  target.frameworks_build_phase.add_file_reference(framework, true)
  target.build_configurations.each do |configuration|
    paths = Array(configuration.build_settings['FRAMEWORK_SEARCH_PATHS'] || '$(inherited)')
    path = "$(SRCROOT)/#{LIBBIRD}"
    configuration.build_settings['FRAMEWORK_SEARCH_PATHS'] = paths | [path]
  end
end

link_engine(runner, framework)
runner.add_dependency(engine) unless runner.dependencies.any? { |d| d.target == engine }
embedded = runner.copy_files_build_phases.find { |phase| phase.name == 'Embed Frameworks' }
unless embedded.files_references.include?(framework)
  file = embedded.add_file_reference(framework, true)
  file.settings = { 'ATTRIBUTES' => %w[CodeSignOnCopy RemoveHeadersOnCopy] }
end
extension_source = file_in(shared, "#{LIBBIRD}/Extension/LadybirdHelperExtension.m")

embed = runner.copy_files_build_phases.find { |phase| phase.name == 'Embed App Extensions' }
embed ||= runner.new_copy_files_build_phase('Embed App Extensions')
embed.dst_subfolder_spec = '13' # PlugIns

HELPERS.each do |name, helper|
  target = project.targets.find { |candidate| candidate.name == name }
  target ||= project.new_target(:app_extension, name, :ios, DEPLOYMENT_TARGET, nil, :objc)
  target.product_type = 'com.apple.product-type.app-extension'
  target.product_reference.explicit_file_type = 'wrapper.app-extension'
  target.source_build_phase.add_file_reference(extension_source, true)
  link_engine(target, framework)
  target.add_dependency(engine) unless target.dependencies.any? { |d| d.target == engine }

  target.build_configurations.each do |configuration|
    settings = configuration.build_settings
    settings.delete('ASSETCATALOG_COMPILER_APPICON_NAME')
    settings.delete('EX_ENABLE_EXTENSION_POINT_GENERATION')
    settings.delete('SWIFT_OBJC_BRIDGING_HEADER')
    settings.delete('SWIFT_VERSION')
    settings['PRODUCT_NAME'] = '$(TARGET_NAME)'
    settings['PRODUCT_BUNDLE_IDENTIFIER'] = "#{BUNDLE_IDENTIFIER}.#{name}"
    settings['INFOPLIST_FILE'] = "#{LIBBIRD}/Extension/Info.plist"
    settings['GENERATE_INFOPLIST_FILE'] = 'NO'
    settings['LADYBIRD_HELPER_NAME'] = helper
    settings['CLANG_ENABLE_MODULES'] = 'YES'
    settings['CLANG_ENABLE_OBJC_ARC'] = 'YES'
    settings['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
    settings['TARGETED_DEVICE_FAMILY'] = '1,2'
    settings['SKIP_INSTALL'] = 'YES'
    settings['CODE_SIGN_STYLE'] = 'Automatic'
    settings['DEVELOPMENT_TEAM'] = team if team
    settings['MARKETING_VERSION'] = '1.0.0'
    settings['CURRENT_PROJECT_VERSION'] = '1'
    # The framework is in the app, two directories up from the extension.
    settings['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/../../Frameworks']
  end

  # The group and files the Swift extensions had.
  project.main_group.find_subpath(name, false)&.remove_from_project
  FileUtils.rm_rf(File.join(ios, name))

  runner.add_dependency(target) unless runner.dependencies.any? { |d| d.target == target }
  next if embed.files_references.include?(target.product_reference)

  file = embed.add_file_reference(target.product_reference, true)
  file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
end

# Flutter's "Thin Binary" script reads the whole app, so everything is embedded
# before it, or Xcode finds a cycle between them.
thin = runner.build_phases.find { |phase| phase.display_name == 'Thin Binary' }
if thin && runner.build_phases.index(embed) > runner.build_phases.index(thin)
  runner.build_phases.delete(embed)
  runner.build_phases.insert(runner.build_phases.index(thin), embed)
end

project.save
puts "Set up #{HELPERS.size} helper extensions in #{File.join(ios, 'Runner.xcodeproj')}"
