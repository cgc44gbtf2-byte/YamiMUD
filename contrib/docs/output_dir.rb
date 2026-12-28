# frozen_string_literal: true

require "fileutils"

# Where generated documentation may be written (1.0.32), for
# bin/gen-docs-html and the Rakefile. A generator empties its directory
# first, so this decides which directories may be emptied: only one that is
# not there yet, is empty, or was made by a generator (its marker file says
# so, and whether its pages are public or private). Private pages never go
# where public ones are, nor the other way round.
module DocsOutput
  MARKER = ".yamimud-docs"
  KINDS = %w[public private].freeze

  class Refused < StandardError; end

  module_function

  # The real path of a directory that may be emptied and written.
  #
  # out::  the directory asked for.
  # kind:: "public" or "private".
  # root:: the source tree.
  #
  # Raises Refused, having touched nothing.
  def check(out, kind:, root:)
    raise ArgumentError, "kind is public or private" unless KINDS.include?(kind)
    raise Refused, "no output directory given" if out.to_s.strip.empty?

    asked = File.expand_path(out)
    raise Refused, "#{asked} is a symbolic link: name the directory itself" if File.symlink?(asked)

    path = real(asked)
    root = File.realpath(root)
    own = File.join(root, "docs", "generated")
    raise Refused, "#{path} holds YamiMUD itself" if within?(root, path)
    raise Refused, "#{path} is inside the source tree: use a directory under docs/generated, or one outside" if within?(path, root) && !(within?(path, own) && path != own)

    home = begin
      File.realpath(Dir.home)
    rescue StandardError
      nil
    end
    raise Refused, "#{path} is your home directory, or holds it" if home && within?(home, path)
    raise Refused, "#{path} is not a directory" if File.exist?(path) && !File.directory?(path)

    was = marker(path)
    if was
      raise Refused, "#{path} has #{was} documentation: #{kind} documentation goes somewhere else" unless was == kind
    elsif File.directory?(path) && !Dir.empty?(path) && !old_default?(path, own, kind)
      raise Refused, "#{path} is not empty and wasn't made by this generator (no #{MARKER} in it): nothing was deleted. Name a new directory, or empty it yourself"
    end
    path
  end

  # Checks, empties and marks it. Returns its real path.
  def prepare!(out, kind:, root:)
    path = check(out, kind: kind, root: root)
    FileUtils.rm_rf(path, secure: true)
    FileUtils.mkdir_p(path)
    mark!(path, kind)
    path
  end

  def mark!(path, kind) = File.write(File.join(path, MARKER), "#{kind}\n")

  def marker(path)
    f = File.join(path, MARKER)
    return nil unless File.file?(f) && !File.symlink?(f)

    word = File.read(f, 20).to_s.strip
    KINDS.include?(word) ? word : nil
  end

  # What 1.0.30 and 1.0.31 made at the usual places, before there were markers.
  # (Their docs/generated/site may hold private pages: public ones replace it whole.)
  def old_default?(path, own, kind)
    { "public" => %w[api site], "private" => %w[private] }.fetch(kind).any? { |d| path == File.join(own, d) } && File.file?(File.join(path, "index.html"))
  end

  def within?(path, dir) = path == dir || path.start_with?(dir == "/" ? "/" : "#{dir}/")

  # realpath, for a path whose last parts may not exist yet.
  def real(path)
    return File.realpath(path) if File.exist?(path)

    up = File.dirname(path)
    up == path ? path : File.join(real(up), File.basename(path))
  end
end
