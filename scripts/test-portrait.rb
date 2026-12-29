# Run with ruby scripts/test-portrait.rb on macOS. No Xcode project required.
require_relative 'portrait'
require 'digest'
require 'zlib'

root = File.expand_path('..', __dir__)
source = File.join(root, 'assets/brand/osu-portrait.png')
original = File.binread(source)
Dir.mktmpdir('osu portrait ') do |tmp|
  outputs = %w[MimiPrototype SimulatorHarness].map do |target|
    directory = File.join(tmp, target)
    Dir.mkdir(directory)
    path = File.join(directory, 'osu-portrait.png')
    FileUtils.cp(source, path) # Simulate an incremental project with the old asset.
    raise 'Wrong output path' unless prepare_osu_portrait(root, directory) == path
    first = File.stat(path)
    prepare_osu_portrait(root, directory)
    raise 'Rewrote unchanged asset' unless File.stat(path).ino == first.ino
    raise 'Unexpected temporary files' unless Dir.children(directory) == ['osu-portrait.png']
    File.binread(path)
  end
  raise 'Different resources' unless outputs.uniq.size == 1
  raise 'Source changed' unless original == File.binread(source)
  before, after = [original, outputs.first].map { |data| Zlib::Deflate.deflate(data).bytesize - 6 }
  raise 'Portrait compression regression' unless after < before
  puts "Raw DEFLATE bytes: #{before} -> #{after} (saved #{before - after})"
  puts "Source SHA256: #{Digest::SHA256.hexdigest(original)}"
end
