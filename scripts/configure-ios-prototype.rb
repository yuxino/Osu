require 'xcodeproj'
require_relative 'caption-core'
require_relative 'localizations'
require 'fileutils'
require 'securerandom'
require 'json'
root = File.expand_path('..', __dir__)
ios = File.join(root, 'ios')
config = JSON.parse(File.read(File.join(root, 'app.json'))).fetch('expo')
version = config.fetch('version')
build_number = config.fetch('ios').fetch('buildNumber', '1')
project = Xcodeproj::Project.open(File.join(ios, 'osu.xcodeproj'))
host = project.targets.find { |t| t.name == 'osu' }
raise 'osu target missing; run expo prebuild first' unless host
native = File.join(ios, 'MimiPrototype')
FileUtils.mkdir_p(native)
Dir[File.join(root, 'native/ios/*')].each { |f| FileUtils.cp(f, native) }
wire = File.join(native, 'MimiWire.swift')
File.write(wire, "enum MimiWire { static let key = \"#{SecureRandom.hex(32)}\" }\n") unless File.exist?(wire)
group = project.main_group.find_subpath('MimiPrototype', true)
group.set_source_tree('<group>'); group.set_path('MimiPrototype')
# Keep incremental Expo projects from embedding both generations of the portrait.
if (legacy = group.files.find { |f| f.path == 'mimi-maid-v1.png' })
  host.resources_build_phase.remove_file_reference(legacy)
  legacy.remove_from_project
end
character_name = 'osu-portrait.png'
FileUtils.cp(File.join(root, 'assets/brand', character_name), native)
character_ref = group.files.find { |f| f.path == character_name } || group.new_file(character_name)
host.resources_build_phase.add_file_reference(character_ref) unless host.resources_build_phase.files_references.include?(character_ref)
extension = project.targets.find { |t| t.name == 'MimiBroadcast' } || project.new_target(:app_extension, 'MimiBroadcast', :ios, '18.0')
widget = project.targets.find { |t| t.name == 'OsuSubtitles' } || project.new_target(:app_extension, 'OsuSubtitles', :ios, '18.0')
FileUtils.cp(File.join(root, 'native/widget/SubtitleWidget.swift'), native)
# The shared client replaced the old single-provider source. Leave any local
# file intact, but don't compile the obsolete generated copy on incremental builds.
if (old_client = group.files.find { |f| f.path == 'AlibabaClient.swift' })
  [host, extension].each { |t| t.source_build_phase.remove_file_reference(old_client) }
  old_client.remove_from_project
end
files = Dir[File.join(native, '*.{swift,m}')].reject { |f| File.basename(f) == 'AlibabaClient.swift' }
files.each do |file|
 name = File.basename(file)
 ref = group.files.find { |f| f.path == name } || group.new_file(name)
 targets = name == 'SampleHandler.swift' ? [extension] : ['MimiWire.swift', 'DiagnosticStore.swift', 'PCMBacklog.swift'].include?(name) ? [host, extension] : [host]
 targets = [host, extension, widget] if %w[SubtitleActivityAttributes.swift InterfaceLanguage.swift].include?(name)
 targets = [host, extension] if %w[IslandConfiguration.swift AlibabaProtocol.swift LyricTrack.swift MimiCaptionCore.swift].include?(name) || name.start_with?('Realtime')
 targets = [extension] if name == 'BroadcastIslandSession.swift'
 targets = [widget] if name == 'SubtitleWidget.swift'
 targets.each { |t| t.source_build_phase.add_file_reference(ref) unless t.source_build_phase.files_references.include?(ref) }
end
[host, extension].each { |t| link_caption_core(t, '$(PROJECT_DIR)/..') }
team = host.build_configurations.map { |c| c.build_settings['DEVELOPMENT_TEAM'] }.compact.first
def extension_id(host, configuration, suffix)
 base = host.build_configurations.find { |c| c.name == configuration.name }.build_settings.fetch('PRODUCT_BUNDLE_IDENTIFIER')
 "#{base}.#{suffix}"
end
extension.build_configurations.each do |c|
 c.build_settings.merge!({'PRODUCT_NAME'=>'MimiBroadcast','PRODUCT_MODULE_NAME'=>'MimiBroadcast','PRODUCT_BUNDLE_IDENTIFIER'=>extension_id(host, c, 'MimiBroadcast'),'INFOPLIST_FILE'=>'MimiPrototype/Broadcast-Info.plist','GENERATE_INFOPLIST_FILE'=>'NO','SWIFT_VERSION'=>'5.0','IPHONEOS_DEPLOYMENT_TARGET'=>'18.0','TARGETED_DEVICE_FAMILY'=>'1,2','CODE_SIGN_STYLE'=>'Automatic','SKIP_INSTALL'=>'YES','APPLICATION_EXTENSION_API_ONLY'=>'YES','MARKETING_VERSION'=>version,'CURRENT_PROJECT_VERSION'=>build_number,'SWIFT_OPTIMIZATION_LEVEL'=> c.name == 'Release' ? '-O' : '-Onone'})
 c.build_settings['DEVELOPMENT_TEAM'] = team if team
end
widget.build_configurations.each do |c|
 c.build_settings.merge!({'PRODUCT_NAME'=>'OsuSubtitles','PRODUCT_BUNDLE_IDENTIFIER'=>extension_id(host, c, 'OsuSubtitles'),'INFOPLIST_FILE'=>'MimiPrototype/Widget-Info.plist','GENERATE_INFOPLIST_FILE'=>'NO','SWIFT_VERSION'=>'5.0','IPHONEOS_DEPLOYMENT_TARGET'=>'18.0','TARGETED_DEVICE_FAMILY'=>'1,2','CODE_SIGN_STYLE'=>'Automatic','SKIP_INSTALL'=>'YES','APPLICATION_EXTENSION_API_ONLY'=>'YES','MARKETING_VERSION'=>version,'CURRENT_PROJECT_VERSION'=>build_number})
 c.build_settings['DEVELOPMENT_TEAM'] = team if team
end
widget_info = {'CFBundleDisplayName'=>'Osu Subtitles','CFBundleExecutable'=>'$(EXECUTABLE_NAME)','CFBundleIdentifier'=>'$(PRODUCT_BUNDLE_IDENTIFIER)','CFBundleInfoDictionaryVersion'=>'6.0','CFBundleName'=>'$(PRODUCT_NAME)','CFBundlePackageType'=>'XPC!','CFBundleShortVersionString'=>version,'CFBundleVersion'=>build_number,'NSExtension'=>{'NSExtensionPointIdentifier'=>'com.apple.widgetkit-extension'}}
Xcodeproj::Plist.write_to_path(widget_info, File.join(native, 'Widget-Info.plist'))
host.add_dependency(widget) unless host.dependencies.any? { |d| d.target == widget }
host.build_configurations.each { |c| c.build_settings['IPHONEOS_DEPLOYMENT_TARGET']='18.0' }
host.add_dependency(extension) unless host.dependencies.any? { |d| d.target == extension }
phase = host.copy_files_build_phases.find { |p| p.name == 'Embed App Extensions' } || host.new_copy_files_build_phase('Embed App Extensions')
phase.dst_subfolder_spec = '13'
unless phase.files_references.include?(extension.product_reference)
 f=phase.add_file_reference(extension.product_reference); f.settings={'ATTRIBUTES'=>['RemoveHeadersOnCopy']}
end
unless phase.files_references.include?(widget.product_reference)
 f=phase.add_file_reference(widget.product_reference); f.settings={'ATTRIBUTES'=>['RemoveHeadersOnCopy']}
end
info = {'CFBundleDisplayName'=>'Osu Audio','CFBundleExecutable'=>'$(EXECUTABLE_NAME)','CFBundleIdentifier'=>'$(PRODUCT_BUNDLE_IDENTIFIER)','CFBundleInfoDictionaryVersion'=>'6.0','CFBundleName'=>'$(PRODUCT_NAME)','CFBundlePackageType'=>'XPC!','CFBundleShortVersionString'=>version,'CFBundleVersion'=>build_number,'NSExtension'=>{'NSExtensionPointIdentifier'=>'com.apple.broadcast-services-upload','NSExtensionPrincipalClass'=>'$(PRODUCT_MODULE_NAME).SampleHandler','RPBroadcastProcessMode'=>'RPBroadcastProcessModeSampleBuffer'}}
Xcodeproj::Plist.write_to_path(info, File.join(native,'Broadcast-Info.plist'))
info_path = File.join(ios,'osu/Info.plist')
p = Xcodeproj::Plist.read_from_path(info_path)
p['CFBundleDisplayName']='Osu'
p['NSSupportsLiveActivities']=true
p['CFBundleVersion']=build_number
english = add_osu_languages(project, host, [extension, widget], File.join(ios, 'OsuLanguages'))
p['NSSpeechRecognitionUsageDescription'] = english.fetch('speechPurpose')
p['UIBackgroundModes'] = ((p['UIBackgroundModes'] || []) + ['audio']).uniq
Xcodeproj::Plist.write_to_path(p,info_path)
project.save
puts 'Configured Osu host, broadcast extension, and local-only transport.'
