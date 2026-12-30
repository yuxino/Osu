require 'digest'
require 'fileutils'
require 'open3'
require 'tmpdir'

# Match LyricsPainter's 160 px ImageIO limit (64 px overlay, 42 pt header).
# Only replace the generated resource after conversion and validation succeed.
def prepare_osu_portrait(root, directory)
  name = 'osu-portrait.png'
  source = File.join(root, 'assets', 'brand', name)
  destination = File.join(directory, name)
  raise 'Refusing to replace the source portrait' if File.identical?(source, destination)

  # A copied, edited or stale resource must be regenerated. Keep the receipt
  # outside the Xcode resource list and publish it only after validation.
  receipt = File.join(directory, '.osu-portrait.sha256')
  inputs = [source, __FILE__, File.join(__dir__, 'portrait.swift')]
  key = inputs.map { |path| Digest::SHA256.file(path).hexdigest }.join(':')
  if File.file?(destination) && !File.symlink?(destination) && File.file?(receipt) &&
     File.read(receipt) == "#{key}:#{Digest::SHA256.file(destination).hexdigest}"
    return destination
  end

  Dir.mktmpdir('portrait-', directory) do |tmp|
    output = File.join(tmp, name)
    log, status = Open3.capture2e('/usr/bin/xcrun', 'swift', File.join(__dir__, 'portrait.swift'), source, output)
    raise "Portrait resize failed: #{log}" unless status.success?
    info, status = Open3.capture2e('/usr/bin/sips', '-g', 'pixelWidth', '-g', 'pixelHeight',
                                    '-g', 'hasAlpha', '-g', 'format', output)
    expected = ['pixelWidth: 160', 'pixelHeight: 160', 'hasAlpha: yes', 'format: png']
    unless status.success? && (expected - info.lines.map(&:strip)).empty?
      raise "Expected a 160x160 PNG with alpha: #{info}"
    end
    # Bind the receipt to the validated image even if another writer replaces the destination.
    output_digest = Digest::SHA256.file(output).hexdigest
    unless File.file?(destination) && !File.symlink?(destination) && FileUtils.compare_file(output, destination)
      File.rename(output, destination)
    end
    stamp = File.join(tmp, 'receipt')
    File.write(stamp, "#{key}:#{output_digest}")
    File.rename(stamp, receipt)
  end
  destination
end
