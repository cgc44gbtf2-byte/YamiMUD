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
      MAX_ARCHIVE_FILES = Archive::DEFAULT_LIMITS["max_files"]
      MAX_ARCHIVE_BYTES = Archive::DEFAULT_LIMITS["max_bytes"]
      MAX_DOWNLOAD_BYTES = 256 * 1024 * 1024 # compressed
      MAX_JSON_BYTES = 8 * 1024 * 1024
      SHA_PATTERN = /\A[0-9a-f]{40}\z/

      attr_reader :config, :layout

      # `transport` is an optional callable `(method, url, headers, body)`
      # returning `[status_int, response_headers_hash, response_body_string]`
      # for deterministic offline testing.
      # token: given explicitly to a background worker (it has no access to
      # the server's environment); otherwise resolved when needed.
      def initialize(config, layout: nil, transport: nil, token: nil)
        @config = config
        @layout = layout
        @transport = transport
        @token = token
      end

      def token = @token || ConfigHelpers.resolve_token(@config, layout: @layout)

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
        pin_commit(format_release(r))
      end

      def fetch_latest_release
        r = get_json("/repos/#{repository}/releases/latest", allow_404: true)
        r ? pin_commit(format_release(r)) : nil
      end

      # A tag (or a release's target branch) is a name that can be moved:
      # resolve it to the commit it names now, and download that commit, so
      # what is staged, validated and approved is exactly one immutable tree.
      def resolve_commit(ref)
        raise ValidationError, "invalid ref: #{ref}" unless ConfigHelpers.valid_ref?(ref.to_s)

        c = get_json("/repos/#{repository}/commits/#{URI.encode_www_form_component(ref.to_s)}")
        sha = c.is_a?(Hash) ? c["sha"].to_s.downcase : ""
        raise Error, "GitHub did not resolve #{ref} to a commit" unless SHA_PATTERN.match?(sha)

        sha
      end

      def pin_commit(info)
        sha = resolve_commit(info["tag"] || info["commit"])
        info.merge("commit" => sha, "short_commit" => sha[0, 12], "tarball_url" => "#{API_BASE}/repos/#{repository}/tarball/#{sha}")
      end

      def fetch_branch_head(branch_name = branch)
        raise ValidationError, "invalid branch: #{branch_name}" unless ConfigHelpers.valid_ref?(branch_name.to_s)

        c = get_json("/repos/#{repository}/commits/#{URI.encode_www_form_component(branch_name.to_s)}")
        sha = c["sha"].to_s.downcase
        raise Error, "GitHub did not resolve #{branch_name} to a commit" unless SHA_PATTERN.match?(sha)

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
        return pin_commit(format_release(rel)) if rel

        c = get_json("/repos/#{repository}/commits/#{URI.encode_www_form_component(ref)}")
        sha = c["sha"].to_s.downcase
        raise Error, "GitHub did not resolve #{ref} to a commit" unless SHA_PATTERN.match?(sha)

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

      # Streams a release tarball to dest_path, never holding it in memory:
      # the compressed size limit and the deadline are enforced while bytes
      # arrive, the SHA-256 is computed on the way, and a partial file is
      # removed on any failure. expected_sha256 (when given) must match.
      def download_archive(url:, dest_path:, expected_sha256: nil, max_bytes: nil, timeout: nil)
        ConfigHelpers.validate_url!(url, @config)
        limit = (max_bytes || @config["deployment.archive.max_download_bytes"] || MAX_DOWNLOAD_BYTES).to_i
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + (timeout || @config["deployment.archive.timeout"] || 300).to_i
        FileUtils.mkdir_p(File.dirname(dest_path))
        tmp = "#{dest_path}.part"
        digest = Digest::SHA256.new
        size = 0
        File.open(tmp, File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |out|
          request_stream("GET", url, accept: "application/vnd.github+json") do |chunk|
            size += chunk.bytesize
            raise ValidationError, "release archive is larger than #{limit} bytes (download stopped)" if size > limit
            raise ValidationError, "release download timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

            digest << chunk
            out.write(chunk)
          end
          out.fsync
        end
        actual_sha = digest.hexdigest
        if expected_sha256 && !expected_sha256.to_s.empty? && actual_sha.downcase != expected_sha256.to_s.downcase
          raise ValidationError, "release artifact SHA-256 mismatch (expected #{expected_sha256}, got #{actual_sha})"
        end

        File.rename(tmp, dest_path)
        { "path" => dest_path, "bytes" => size, "sha256" => actual_sha }
      ensure
        FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
      end

      # Extracts with the bounded streaming extractor (Archive), into a
      # directory that must not already hold files.
      def extract_tarball!(tar_gz_path, dest_dir, expect_commit: nil)
        FileUtils.rm_rf(dest_dir) if File.directory?(dest_dir) && Dir.empty?(dest_dir)
        Archive.new(Archive.limits_from(@config)).extract!(tar_gz_path, dest_dir, expect_commit: expect_commit)
                                                 .merge("dir" => File.expand_path(dest_dir))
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

      # Streams a GET response body to the block in chunks (redirects
      # followed, the token only ever sent to GitHub's own hosts).
      def request_stream(method, url, accept: nil, redirects: 0, &blk)
        raise Error, "too many HTTP redirects" if redirects > MAX_REDIRECTS

        uri = ConfigHelpers.validate_url!(url, @config)
        headers = request_headers(uri, accept, {})
        if @transport
          status, resp_headers, body = @transport.call(method, uri.to_s, headers, nil)
          if [301, 302, 303, 307, 308].include?(status)
            return request_stream("GET", redirect_target!(resp_headers), accept: accept, redirects: redirects + 1, &blk)
          end
          raise Error, "GitHub request failed (HTTP #{status})" unless status.between?(200, 299)

          body = body.to_s.b
          (0...body.bytesize).step(64 * 1024) { |i| yield body.byteslice(i, 64 * 1024) }
          return
        end
        location = nil
        http_start(uri) do |http|
          req = Net::HTTP::Get.new(uri)
          headers.each { |k, v| req[k] = v }
          http.request(req) do |resp|
            code = resp.code.to_i
            if [301, 302, 303, 307, 308].include?(code)
              location = resp["location"]
              raise Error, "GitHub redirect missing Location header" if location.to_s.empty?
            elsif !code.between?(200, 299)
              raise Error, "GitHub request failed (HTTP #{code})"
            else
              resp.read_body(&blk)
            end
          end
        end
        request_stream("GET", location, accept: accept, redirects: redirects + 1, &blk) if location
      rescue SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => e
        raise Error, "GitHub network error: #{ConfigHelpers.redact_text(e.message)}"
      end

      def redirect_target!(headers)
        loc = headers["location"] || headers["Location"]
        raise Error, "GitHub redirect missing Location header" if loc.nil? || loc.empty?

        loc
      end

      def request_headers(uri, accept, extra)
        token = self.token
        h = { "User-Agent" => USER_AGENT, "X-GitHub-Api-Version" => "2022-11-28" }.merge(extra)
        h["Accept"] = accept if accept
        h["Authorization"] = "Bearer #{token}" if token && %w[api.github.com github.com codeload.github.com].include?(uri.host.to_s.downcase)
        h
      end

      def http_start(uri, &blk)
        timeout = (@config["deployment.http_timeout"] || 20).to_i.clamp(2, 120)
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, verify_mode: OpenSSL::SSL::VERIFY_PEER,
                                            open_timeout: timeout, read_timeout: timeout, write_timeout: timeout, &blk)
      end

      def request_raw(method, url, accept: nil, headers: {}, body: nil, allow_404: false, redirects: 0)
        raise Error, "too many HTTP redirects" if redirects > MAX_REDIRECTS

        uri = ConfigHelpers.validate_url!(url, @config)
        token = self.token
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
        raise Error, "GitHub response too large" if resp_body.to_s.bytesize > MAX_JSON_BYTES && method.upcase == "GET"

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
