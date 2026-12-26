require 'json'
require 'fileutils'

# Keep one editable catalog per language. Xcode compiles the generated localized
# string tables, including the permission text which iOS reads before app launch.
def add_osu_languages(project, host, extensions, directory)
  group = project.main_group.find_subpath('OsuLanguages', true)
  group.set_source_tree('<group>')
  group.set_path(File.basename(directory))
  catalogs = Dir[File.expand_path('../native/locales/*.json', __dir__)].sort.to_h do |path|
    [File.basename(path, '.json'), JSON.parse(File.read(path))]
  end
  english = catalogs.fetch('en')
  project.root_object.known_regions |= catalogs.keys
  { 'Osu.strings' => [host, *extensions], 'InfoPlist.strings' => [host] }.each do |filename, targets|
    group_ref = group.children.find { |ref| ref.name == filename } || group.new_variant_group(filename)
    catalogs.each do |code, strings|
      raise "Missing translations for #{code}" unless strings.keys.sort == english.keys.sort
      relative = "#{code}.lproj/#{filename}"
      FileUtils.mkdir_p(File.join(directory, "#{code}.lproj"))
      entries = filename == 'Osu.strings' ? strings : {'NSSpeechRecognitionUsageDescription' => strings.fetch('speechPurpose')}
      Xcodeproj::Plist.write_to_path(entries, File.join(directory, relative))
      ref = group_ref.files.find { |file| file.path == relative } || group_ref.new_file(relative)
      ref.name = code
      ref.last_known_file_type = 'text.plist.strings'
    end
    targets.each do |target|
      phase = target.resources_build_phase
      phase.add_file_reference(group_ref) unless phase.files_references.include?(group_ref)
    end
  end
  english
end
