# frozen_string_literal: true

require "net/http"
require "rubygems/package"

module YamiMUD
  module Deployment
    # Pure-Ruby GitHub REST API client and safe tarball extractor.
    #
    # Supports:
    #   - Public and private repositories (Bearer token from env or 0600 secret file)
    #   - Branches, tags, releases, and exact commit SHAs
    #   - Stable (releases) and development (branch/prereleases) channels
    #   - Commit/tag comparison diffs and release notes
    #   - Safe tarball download + SHA-256 verification + traversal-safe extraction
    #   - Optional authenticated deployment notification webhook POST
    #
    # No external gems, no shell commands, and no token exposure in logs/errors.
    class GitHubClient
      API_BASE = "https://api.github.com"
      USER_AGENT = "YamiMUD-Deployer/#{YamiMUD::VERSION}".freeze
      MAX_REDIRECTS = 5
      MAX_ARCHIVE_FILES = 10_000
      MAX_ARCHIVE_BYTES = 250 * 1024 * 1024

      attr_reader :config, :layout

      # `transport` is an optional callable `(method, url, headers, body)`
      # returning `[status_int, response_headers_hash, response_body_string]`
      # for deterministic offline testing.
      def initialize(config, layout: nil, transport: nil)
        @config = config
        @layout = layout
        @transport = transport
      end

      def repository
        repo = @config["deployment.repository"].to_s.strip
        raise ValidationError, "deployment.repository is not configured" if repo.empty?
        raise ValidationError, "invalid GitHub repository slug: #{repo}" unless ConfigHelpers.valid_repo_slug?(repo)

        repo
      end

      def branch = (@config["deployment.branch"] || "main").to_s.strip
      def channel = (@config["deployment.channel"] || "stable").to_s.strip

      def latest_update(ref: nil)
        if ref && !ref.to_s.empty?
          return resolve_ref(ref.to_s)
        end

        if channel == "stable"
          rel = fetch_latest_release
          return rel if rel
        end
        fetch_branch_head(branch)
      end

      def list_releases(limit: 20)
        per = limit.to_i.clamp(1, 50)
        data = get_json("/repos/#{repository}/releases?per_page=#{per}")
        releases = Array(data).select { |r| r.is_a?(Hash) && !r["draft"] }
        releases.reject! { |r| r["prerelease"] } if channel == "stable"
        releases.map { |r| format_release(r) }
      end

      def list_tags(limit: 20)
        per = limit.to_i.clamp(1, 50)
        data = get_json("/repos/#{repository}/tags?per_page=#{per}")
        Array(data).select { |t| t.is_a?(Hash) }.map do |t|
          {
            "tag" => t["name"],
            "commit" => t.dig("commit", "sha"),
            "tarball_url" => t["tarball_url"]
          }
        end
      end

      def fetch_release_by_tag(tag)
        raise ValidationError, "invalid tag: #{tag}" unless ConfigHelpers.valid_ref?(tag.to_s)

        r = get_json("/repos/#{repository}/releases/tags/#{URI.encode_www_form_component(tag.to_s)}")
        format_release(r)
      end

      def fetch_latest_release
        r = get_json("/repos/#{repository}/releases/latest", allow_404: true)
        r ? format_release(r) : nil
      end

      def fetch_branch_head(branch_name = branch)
        raise ValidationError, "invalid branch: #{branch_name}" unless ConfigHelpers.valid_ref?(branch_name.to_s)

        c = get_json("/repos/#{repository}/commits/#{URI.encode_www_form_component(branch_name.to_s)}")
        sha = c["sha"].to_s
        {
          "source" => "branch",
          "channel" => channel,
          "ref" => branch_name,
          "tag" => nil,
          "version" => nil,
          "commit" => sha,
          "short_commit" => sha[0, 12],
          "name" => "#{branch_name}@#{sha[0, 8]}",
          "notes" => c.dig("commit", "message").to_s,
          "published_at" => c.dig("commit", "committer", "date") || c.dig("commit", "author", "date"),
          "tarball_url" => "#{API_BASE}/repos/#{repository}/tarball/#{sha}",
          "prerelease" => channel != "stable"
        }
      end

      def resolve_ref(ref)
        raise ValidationError, "invalid ref: #{ref}" unless ConfigHelpers.valid_ref?(ref.to_s)

        # Try release by tag first, then commit/branch lookup.
        rel = get_json("/repos/#{repository}/releases/tags/#{URI.encode_www_form_component(ref)}", allow_404: true)
        return format_release(rel) if rel

        c = get_json("/repos/#{repository}/commits/#{URI.encode_www_form_component(ref)}")
        sha = c["sha"].to_s
        {
          "source" => "commit",
          "channel" => channel,
          "ref" => ref,
          "tag" => nil,
          "version" => nil,
          "commit" => sha,
          "short_commit" => sha[0, 12],
          "name" => "#{ref}@#{sha[0, 8]}",
          "notes" => c.dig("commit", "message").to_s,
          "published_at" => c.dig("commit", "committer", "date") || c.dig("commit", "author", "date"),
          "tarball_url" => "#{API_BASE}/repos/#{repository}/tarball/#{sha}",
          "prerelease" => false
        }
      end

      def compare(base_ref, head_ref)
        raise ValidationError, "invalid base ref" unless ConfigHelpers.valid_ref?(base_ref.to_s)
        raise ValidationError, "invalid head ref" unless ConfigHelpers.valid_ref?(head_ref.to_s)

        b = URI.encode_www_form_component(base_ref.to_s)
        h = URI.encode_www_form_component(head_ref.to_s)
        data = get_json("/repos/#{repository}/compare/#{b}...#{h}")
        files = Array(data["files"]).filter_map { |f| f.is_a?(Hash) ? f["filename"] : nil }
        commits = Array(data["commits"]).map do |c|
          {
            "sha" => c["sha"].to_s[0, 12],
            "message" => c.dig("commit", "message").to_s.lines.first.to_s.strip,
            "author" => c.dig("commit", "author", "name"),
            "date" => c.dig("commit", "author", "date")
          }
        end
        {
          "status" => data["status"],
          "ahead_by" => data["ahead_by"].to_i,
          "behind_by" => data["behind_by"].to_i,
          "files" => files,
          "commits" => commits
        }
      end

      # Downloads a release tarball (from tarball_url or exact commit/tag) and
      # verifies its SHA-256 digest if `expected_sha256` is given.
      def download_archive(url:, dest_path:, expected_sha256: nil)
        ConfigHelpers.validate_url!(url, @config)
        body = request_raw("GET", url, accept: "application/vnd.github+json")
        actual_sha = Digest::SHA256.hexdigest(body)
        if expected_sha256 && !expected_sha256.to_s.empty? && actual_sha.downcase != expected_sha256.to_s.downcase
          raise ValidationError, "release artifact SHA-256 mismatch (expected #{expected_sha256}, got #{actual_sha})"
        end

        FileUtils.mkdir_p(File.dirname(dest_path))
        AtomicFile.write(dest_path, body, fsync: true)
        { "path" => dest_path, "bytes" => body.bytesize, "sha256" => actual_sha }
      end

      # Safely extracts a .tar.gz archive into `dest_dir` in pure Ruby.
      # Rejects absolute paths, `..` traversal, symlinks escaping `dest_dir`,
      # and archives exceeding safety caps. Strips GitHub's single top-level
      # directory wrapper automatically.
      def extract_tarball!(tar_gz_path, dest_dir)
        FileUtils.rm_rf(dest_dir)
        FileUtils.mkdir_p(dest_dir)
        base = File.realpath(dest_dir)
        file_count = 0
        total_bytes = 0
        entries = []

        File.open(tar_gz_path, "rb") do |io|
          Zlib::GzipReader.wrap(io) do |gz|
            Gem::Package::TarReader.new(gz) do |tar|
              tar.each do |entry|
                name = entry.full_name.to_s.sub(%r{\A\./}, "")
                next if name.empty? || name == "." || name == "pax_global_header" || entry.header.typeflag == "g" || entry.header.typeflag == "x"

                entries << [name, entry.directory?, entry.symlink?, entry.header.mode, entry.header.linkname, entry.file? ? entry.read : nil]
              end
            end
          end
        end

        # Reject any raw unsafe path or symlink BEFORE wrapper-prefix detection.
        entries.each do |raw_name, _is_dir, is_symlink, _mode, _linkname, _content|
          raise ValidationError, "archive contains unsafe path: #{raw_name}" if raw_name.start_with?("/") || raw_name.split(%r{[/\\]}).include?("..")
          raise ValidationError, "archive contains symlink (refused for security): #{raw_name}" if is_symlink
        end

        # Detect single common top-level wrapper directory (GitHub tarballs).
        tops = entries.map { |e| e[0].split("/").first }.uniq
        strip_prefix = if tops.size == 1 && !tops.first.start_with?(".") &&
                          entries.all? { |e| e[0] == tops.first || e[0].start_with?("#{tops.first}/") }
                         "#{tops.first}/"
                       else
                         ""
                       end

        entries.each do |raw_name, is_dir, is_symlink, mode, _linkname, content|
          rel = strip_prefix.empty? ? raw_name : raw_name.delete_prefix(strip_prefix)
          rel = rel.sub(%r{/\z}, "")
          next if rel.empty?

          raise ValidationError, "archive contains unsafe path: #{rel}" if rel.start_with?("/") || rel.split(%r{[/\\]}).include?("..")
          raise ValidationError, "archive contains symlink (refused for security): #{rel}" if is_symlink

          target = File.expand_path(File.join(base, rel))
          raise ValidationError, "archive entry escapes staging root: #{rel}" unless target == base || target.start_with?("#{base}/")

          if is_dir
            FileUtils.mkdir_p(target)
          else
            file_count += 1
            raise ValidationError, "archive exceeds max file count (#{MAX_ARCHIVE_FILES})" if file_count > MAX_ARCHIVE_FILES

            data = content || ""
            total_bytes += data.bytesize
            raise ValidationError, "archive exceeds max uncompressed size (#{MAX_ARCHIVE_BYTES} bytes)" if total_bytes > MAX_ARCHIVE_BYTES

            FileUtils.mkdir_p(File.dirname(target))
            File.binwrite(target, data)
            exec_bit = (mode.to_i & 0o111).positive? || rel.start_with?("bin/")
            File.chmod(exec_bit ? 0o755 : 0o644, target)
          end
        end

        { "files" => file_count, "bytes" => total_bytes, "dir" => base }
      rescue Zlib::Error, Gem::Package::TarInvalidError => e
        FileUtils.rm_rf(dest_dir)
        raise ValidationError, "corrupt release archive: #{e.message}"
      rescue StandardError
        FileUtils.rm_rf(dest_dir)
        raise
      end

      # Sends an optional authenticated deployment notification (e.g., to a
      # configured webhook URL on an approved host).
      def send_notification(payload)
        url = @config["deployment.notify_url"].to_s.strip
        return false if url.empty?

        ConfigHelpers.validate_url!(url, @config)
        body = JSON.generate(payload)
        headers = { "Content-Type" => "application/json", "User-Agent" => USER_AGENT }
        secret_env = @config["deployment.notify_secret_env"].to_s.strip
        if !secret_env.empty? && ENV[secret_env] && !ENV[secret_env].empty?
          sig = OpenSSL::HMAC.hexdigest("SHA256", ENV[secret_env], body)
          headers["X-YamiMUD-Signature-256"] = "sha256=#{sig}"
        end
        request_raw("POST", url, headers: headers, body: body)
        true
      rescue StandardError => e
        Log.warn("deployment notification failed: #{ConfigHelpers.redact_text(e.message)}")
        false
      end

      private

      def format_release(r)
        tag = r["tag_name"].to_s
        sha = r["target_commitish"].to_s
        assets = Array(r["assets"]).select { |a| a.is_a?(Hash) }.map do |a|
          {
            "name" => a["name"],
            "url" => a["browser_download_url"],
            "size" => a["size"],
            "digest" => a["digest"]
          }.compact
        end
        {
          "source" => "release",
          "channel" => channel,
          "ref" => tag,
          "tag" => tag,
          "version" => tag.sub(/\Av/, ""),
          "commit" => sha,
          "short_commit" => sha[0, 12],
          "name" => r["name"].to_s.empty? ? tag : r["name"].to_s,
          "notes" => r["body"].to_s,
          "published_at" => r["published_at"] || r["created_at"],
          "tarball_url" => r["tarball_url"] || "#{API_BASE}/repos/#{repository}/tarball/#{tag}",
          "assets" => assets,
          "prerelease" => r["prerelease"] == true
        }
      end

      def get_json(path, allow_404: false)
        url = path.start_with?("https://") ? path : "#{API_BASE}#{path}"
        ConfigHelpers.validate_url!(url, @config)
        raw = request_raw("GET", url, accept: "application/vnd.github+json", allow_404: allow_404)
        return nil if raw.nil?

        JSON.parse(raw)
      rescue JSON::ParserError => e
        raise Error, "GitHub API returned invalid JSON: #{e.message}"
      end

      def request_raw(method, url, accept: nil, headers: {}, body: nil, allow_404: false, redirects: 0)
        raise Error, "too many HTTP redirects" if redirects > MAX_REDIRECTS

        uri = ConfigHelpers.validate_url!(url, @config)
        token = ConfigHelpers.resolve_token(@config, layout: @layout)
        req_headers = { "User-Agent" => USER_AGENT, "X-GitHub-Api-Version" => "2022-11-28" }.merge(headers)
        req_headers["Accept"] = accept if accept
        # Only send the GitHub token to GitHub API hosts, never to arbitrary redirect targets.
        if token && %w[api.github.com github.com codeload.github.com].include?(uri.host.to_s.downcase)
          req_headers["Authorization"] = "Bearer #{token}"
        end

        status, resp_headers, resp_body = perform_http(method, uri, req_headers, body)
        if [301, 302, 303, 307, 308].include?(status)
          loc = resp_headers["location"] || resp_headers["Location"]
          raise Error, "GitHub redirect missing Location header" if loc.nil? || loc.empty?

          return request_raw("GET", loc, accept: accept, allow_404: allow_404, redirects: redirects + 1)
        end
        return nil if allow_404 && status == 404
        unless status.between?(200, 299)
          safe_msg = ConfigHelpers.redact_text(resp_body.to_s[0, 200], [token])
          raise Error, "GitHub request failed (HTTP #{status}): #{safe_msg}"
        end

        resp_body
      end

      def perform_http(method, uri, headers, body)
        if @transport
          return @transport.call(method, uri.to_s, headers, body)
        end

        timeout = (@config["deployment.http_timeout"] || 20).to_i.clamp(2, 120)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        http.open_timeout = timeout
        http.read_timeout = timeout

        req = case method.upcase
              when "POST" then Net::HTTP::Post.new(uri)
              else Net::HTTP::Get.new(uri)
              end
        headers.each { |k, v| req[k] = v }
        req.body = body if body

        resp = http.request(req)
        resp_headers = {}
        resp.each_header { |k, v| resp_headers[k.downcase] = v }
        [resp.code.to_i, resp_headers, resp.body.to_s]
      rescue SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => e
        raise Error, "GitHub network error: #{ConfigHelpers.redact_text(e.message)}"
      end
    end
  end
end
