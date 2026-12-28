# frozen_string_literal: true

# CI: builds the release archive (a .tar.gz of the tracked tree, without
# runtime state), then checks it the way the deployment system will:
# extracted with its own bounded extractor (Deployment::Archive) into a
# fresh directory, every file compared byte for byte with the tree, the
# tree digest (Deployment::Manifest) recorded, and SHA256SUMS written.
#
#   ruby contrib/ci/release_archive.rb OUT_DIR
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__))
require "yamimud"
require "rubygems/package"
require "zlib"
require "tmpdir"

root = File.expand_path("../..", __dir__)
out = File.expand_path(ARGV[0] || "dist")
FileUtils.mkdir_p(out)
version = YamiMUD::VERSION
name = "YamiMUD-v#{version}"
files = if File.directory?(File.join(root, ".git"))
          `git -C #{root} ls-files -z`.split("\0")
        else
          Dir.glob("**/*", File::FNM_DOTMATCH, base: root).reject { |f| f.match?(%r{\A(\.git|tmp|data|log)(/|\z)}) || File.directory?(File.join(root, f)) }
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
problems = []
Dir.mktmpdir do |tmp|
  dest = File.join(tmp, "x")
  res = YamiMUD::Deployment::Archive.new.extract!(tarball, dest)
  problems << "file count #{res['files']} != #{files.size}" unless res["files"] == files.size
  files.each do |f|
    a = File.join(dest, f)
    problems << "#{f} differs after extraction" unless File.file?(a) && File.binread(a) == File.binread(File.join(root, f))
  end
  digest = YamiMUD::Deployment::Manifest.digest(dest)
  File.write(File.join(out, "#{name}.tree-digest"), "#{digest}\n")
  puts "tree digest #{digest} (#{files.size} files)"
end
sha = Digest::SHA256.file(tarball).hexdigest
File.write(File.join(out, "SHA256SUMS"), Dir.children(out).sort.reject { |c| c == "SHA256SUMS" }.map { |c| "#{Digest::SHA256.file(File.join(out, c)).hexdigest}  #{c}\n" }.join)
puts "#{File.basename(tarball)} #{File.size(tarball)} bytes sha256 #{sha}"
problems.each { |p| warn p }
exit(problems.empty? ? 0 : 1)
