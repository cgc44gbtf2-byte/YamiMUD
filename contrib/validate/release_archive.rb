# frozen_string_literal: true

# Builds the release archives (a .zip and a .tar.gz of the tree, without
# runtime state), then checks each the way an update will: extracted with
# the deployment system's own bounded extractor (Deployment::Archive) into
# a fresh directory and every file compared byte for byte with the tree.
# Writes the tree's digest (Deployment::Manifest) and SHA256SUMS. Nothing is
# sent anywhere.
#
#   ruby contrib/validate/release_archive.rb [OUT_DIR]     # or: rake release
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__))
require "yamimud"
require "rubygems/package"
require "zlib"
require "tmpdir"
require_relative "zip_writer"

root = File.expand_path("../..", __dir__)
out = File.expand_path(ARGV[0] || "dist")
FileUtils.mkdir_p(out)
version = YamiMUD::VERSION
name = "YamiMUD-Engine-v#{version}"
files = if File.directory?(File.join(root, ".git"))
          `git -C #{root} ls-files -z`.split("\0")
        else
          Dir.glob("**/*", File::FNM_DOTMATCH, base: root).reject { |f| f.match?(%r{\A(\.git|\.bundle|\.claude|tmp|data[^/]*|log|backups[^/]*|releases[^/]*|shared[^/]*|deployment[^/]*|current|coverage|dist|docs/generated)(/|\z)}) || File.directory?(File.join(root, f)) }
        end
# (1.0.30) what GitHub leaves out of its own archives stays out of this one
ignored = File.file?(File.join(root, ".gitattributes")) ? File.read(File.join(root, ".gitattributes")).scan(%r{^/(\S+) export-ignore$}).flatten : []
files = files.reject { |f| ignored.include?(f) }.select { |f| File.file?(File.join(root, f)) && !File.symlink?(File.join(root, f)) }.sort
tarball = File.join(out, "#{name}.tar.gz")
File.open(tarball, "wb") do |io|
  Zlib::GzipWriter.wrap(io) do |gz|
    Gem::Package::TarWriter.new(gz) do |tar|
      files.each do |f|
        full = File.join(root, f)
        tar.add_file_simple("#{name}/#{f}", File.stat(full).mode & 0o755, File.size(full)) { |t| t.write(File.binread(full)) }
      end
    end
  end
end
zipfile = File.join(out, "#{name}.zip")
ZipWriter.write(zipfile, files.map { |f| ["#{name}/#{f}", File.join(root, f)] })
problems = []
digests = [zipfile, tarball].map do |archive|
  Dir.mktmpdir do |tmp|
    dest = File.join(tmp, "x")
    res = YamiMUD::Deployment::Archive.new.extract!(archive, dest)
    what = File.basename(archive)
    problems << "#{what}: file count #{res['files']} != #{files.size}" unless res["files"] == files.size
    files.each do |f|
      a = File.join(dest, f)
      problems << "#{what}: #{f} differs after extraction" unless File.file?(a) && File.binread(a) == File.binread(File.join(root, f))
      problems << "#{what}: #{f} lost its executable bit" if File.executable?(File.join(root, f)) && !File.executable?(a)
    end
    YamiMUD::Deployment::Manifest.digest(dest)
  end
end
problems << "the .zip and the .tar.gz hold different trees" unless digests.uniq.size == 1
File.write(File.join(out, "#{name}.tree-digest"), "#{digests.first}\n")
puts "tree digest #{digests.first} (#{files.size} files)"
made = [zipfile, tarball, File.join(out, "#{name}.tree-digest")]
File.write(File.join(out, "SHA256SUMS"), made.map { |f| "#{Digest::SHA256.file(f).hexdigest}  #{File.basename(f)}
" }.join)
[zipfile, tarball].each { |f| puts "#{File.basename(f)} #{File.size(f)} bytes sha256 #{Digest::SHA256.file(f).hexdigest}" }
problems.each { |p| warn p }
exit(problems.empty? ? 0 : 1)
