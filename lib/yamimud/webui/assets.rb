# frozen_string_literal: true

module YamiMUD
  module WebUI
    # The files of the web client (public/client), read once at start and
    # served from memory by the WebSocket listener (WebSocket::Codec).
    #
    # Only what is listed here can be fetched: a request names an entry of
    # a fixed table, never a path on disk. There is no build step: the
    # scripts are plain files, joined in the order of SCRIPTS into one
    # response so that opening the client takes three requests (each is a
    # connection, and connections are counted per host).
    class Assets
      Asset = Struct.new(:type, :body, :etag, :csp, keyword_init: true)

      SCRIPTS = %w[core settings store net ansi terminal chat input hotbar panels map atlas login main].freeze
      HTML = "text/html; charset=utf-8"
      CSS = "text/css; charset=utf-8"
      JS = "text/javascript; charset=utf-8"
      WOFF = "font/woff"
      # The client's own typefaces (SIL Open Font License, texts beside them).
      FONTS = %w[JetBrainsMono-Regular JetBrainsMono-Bold Tektur-Regular Tektur-Medium InstrumentSans-Regular InstrumentSans-Bold].freeze

      DIR = File.join(ROOT, "public", "client")
      CLASSIC = File.join(ROOT, "public", "webclient.html")

      # path: the WebSocket path the client lives at ("/", "/play").
      def initialize(path: "/", dir: DIR, classic: CLASSIC)
        @path = path.to_s.empty? ? "/" : path.to_s
        base = @path.end_with?("/") ? @path : "#{@path}/"
        # relative to the page, so that a proxy may serve it under a prefix
        prefix = @path.end_with?("/") ? "" : "#{File.basename(@path)}/"
        css = read(dir, "client.css")
        js = self.class.script(dir)
        html = read(dir, "index.html").gsub("{{base}}", prefix).gsub("{{version}}", self.class.stamp(css, js))
        @table = {
          @path => asset(HTML, html, csp: :strict),
          "#{base}client/client.css" => asset(CSS, css),
          "#{base}client/client.js" => asset(JS, js)
        }
        FONTS.each { |f| @table["#{base}client/fonts/#{f}.woff"] = asset(WOFF, File.binread(File.join(dir, "fonts", "#{f}.woff"))) }
        @table["#{base}classic"] = asset(HTML, File.binread(classic), csp: :inline) if File.file?(classic)
        @table.freeze
      end

      # The client's scripts as one: each file's contents inside a single
      # strict function, so nothing is left in the page's global scope.
      def self.script(dir = DIR)
        parts = SCRIPTS.map { |n| "// -- #{n}.js\n#{File.read(File.join(dir, 'js', "#{n}.js"), encoding: 'UTF-8')}" }
        "(function () {\n\"use strict\";\n#{parts.join("\n")}\n})();\n"
      end

      def self.stamp(*texts) = Digest::SHA256.hexdigest(texts.join("\0").b)[0, 12]

      def fetch(path) = @table[path]
      def paths = @table.keys

      # The policy a page is served with. Strict: only this server's own
      # files, nothing inline, no frames, no forms sent anywhere, and
      # connections only to this host.
      def self.policy(kind, host = nil)
        host = nil unless host.to_s.match?(/\A[a-zA-Z0-9.\-]{1,253}(?::\d{1,5})?\z|\A\[[0-9a-fA-F:.]{2,45}\](?::\d{1,5})?\z/)
        ws = host ? "ws://#{host} wss://#{host}" : "ws: wss:"
        if kind == :inline
          return "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self' #{ws}"
        end

        "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self' #{ws}; " \
          "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
      end

      private

      def read(dir, name) = File.read(File.join(dir, name), encoding: "UTF-8")

      def asset(type, body, csp: nil)
        body = body.b.freeze
        Asset.new(type: type, body: body, etag: "\"#{self.class.stamp(body)}\"", csp: csp).freeze
      end
    end
  end
end
