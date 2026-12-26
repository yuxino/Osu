# Add the shared caption archive to a generated Xcode target.
def link_caption_core(target, root)
  target.build_configurations.each do |config|
    settings = config.build_settings
    settings['OSU_ROOT'] = root
    {
      'SWIFT_INCLUDE_PATHS' => '"$(OSU_ROOT)/native/rust/include"',
      'LIBRARY_SEARCH_PATHS' => '"$(OSU_ROOT)/.build/caption-core/$(PLATFORM_NAME)"',
      'OTHER_LDFLAGS' => '-losu_caption_core'
    }.each do |key, value|
      # Xcodeproj reads SWIFT_INCLUDE_PATHS back as one string.
      if key == 'SWIFT_INCLUDE_PATHS'
        original = Array(settings[key]).join(' ').gsub(value, '').strip
        settings[key] = [original.empty? ? '$(inherited)' : original, value].join(' ')
      else
        settings[key] = (Array(settings.fetch(key, '$(inherited)')) + [value]).uniq
      end
    end
  end
end
