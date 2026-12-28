# frozen_string_literal: true

module YamiMUD
  # Translations of the game's text (1.0.30, docs/LOCALIZATION.md).
  #
  # English is the language of the engine and of every bundled pack, and is
  # written in the code, beside the place it is used. A translation is looked
  # up by key and falls back, in order, to: the locale's parent ("pt" for
  # "pt-BR"), the English files, the English in the code. A missing or broken
  # translation therefore shows English, never an error and never a key.
  #
  #   engine.localization.t("yamimud.creation.taken", "That name is already taken.")
  #   api.t("my_pack.greeting", "Welcome, %{name}.", name: char.name)
  #
  # Files are YAML, one language each: <code>locales/<locale>.yml</code> in a
  # content pack, and lib/yamimud/locales for the engine's own. A pack's files
  # are read when it loads, again when it reloads, and forgotten when it is
  # unloaded; a later pack's text replaces an earlier one's.
  #
  # Dependencies: the i18n gem, and only when a locale other than English is
  # chosen. Without it the game is in English and the log says why.
  #
  # Permissions: none; any code may ask. Persistence: nothing is saved.
  # Thread-safety: files are loaded on the game loop; lookups change nothing.
  class Localization
    DEFAULT = "en"
    LOCALE = /\A[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*\z/
    KEY = /\A[a-z0-9_]+(?:\.[a-z0-9_]+)*\z/
    MAX_FILE = 2_000_000 # bytes
    ENGINE_DIR = File.join(__dir__, "locales")

    # The game's language.
    attr_reader :locale

    # locale:: "en" (the default) or another language's code, e.g. "es" or "pt-BR".
    #
    # Raises ConfigError for something that isn't a language code.
    def initialize(locale = DEFAULT)
      @locale = (locale.nil? || locale.to_s.empty? ? DEFAULT : locale.to_s)
      raise ConfigError, "localization.locale: #{@locale.inspect} is not a language code (en, es, pt-BR)" unless LOCALE.match?(@locale)

      @sources = {} # "engine" or a pack's name => { locale => { key => text } }, in the order they load
      @backend = nil
      return if @locale == DEFAULT

      if OptionalGem.available?("i18n")
        add("engine", ENGINE_DIR)
      else
        Log.warn("localization.locale is #{@locale}, but the i18n gem isn't installed: the game is in English (docs/LOCALIZATION.md)")
      end
    end

    # Whether translations are looked up at all.
    def active? = @locale != DEFAULT && OptionalGem.available?("i18n")

    # A text in the game's language (or another).
    #
    # key::     dotted lower-case words, e.g. "my_pack.shop.closed".
    # default:: the English, with %{name} where a value goes.
    # locale::  another language than the game's, for one lookup.
    # vars::    the values; +count+ also chooses between a translation's +one+ and +other+.
    #
    # Returns a String, always: whatever is wrong with a translation (missing,
    # not text, a value it names that wasn't given), the English is used.
    def t(key, default = nil, locale: nil, **vars)
      text = lookup(key.to_s, (locale || @locale).to_s, vars) if active? && KEY.match?(key.to_s)
      text || fill(default || key.to_s, vars)
    end

    # The languages there are files for, English first.
    def locales = [DEFAULT, *@sources.values.flat_map(&:keys).uniq.sort].uniq

    # Keys the other languages' files (or the English files) have and this one lacks.
    def missing(locale)
      all = @sources.values.flat_map { |s| s.values.flat_map(&:keys) }.uniq
      all.sort - @sources.values.flat_map { |s| (s[locale] || {}).keys }
    end

    # Reads the files of a directory (none there: nothing happens).
    #
    # Raises ContentError naming the file when one can't be read, isn't a
    # Hash under its own locale, or holds anything but text.
    def add(source, dir)
      files = Dir[File.join(dir, "*.yml")].sort
      @sources.delete(source)
      @sources[source] = files.to_h { |f| read(f) } unless files.empty?
      @backend = nil
    end

    # A pack was loaded, or reloaded, from this directory.
    def pack_loaded(name, root) = active? && add(name.to_s, File.join(root, "locales"))

    def pack_unloaded(name)
      @backend = nil if @sources.delete(name.to_s)
    end

    private

    # Read with safe_load (i18n's own reader would build any object a file
    # names), then handed to i18n as plain text.
    def read(file)
      locale = File.basename(file, ".yml")
      raise ContentError, "#{file}: not a language code" unless LOCALE.match?(locale)
      raise ContentError, "#{file}: larger than #{MAX_FILE} bytes" if File.size(file) > MAX_FILE

      data = YAML.safe_load(File.read(file, encoding: "UTF-8"), aliases: false)
      raise ContentError, "#{file}: everything goes under #{locale}:" unless data.is_a?(Hash) && data.keys == [locale]

      [locale, flatten(data[locale] || {}, file)]
    rescue Psych::Exception => e
      raise ContentError, "#{file}: #{e.message}"
    end

    def flatten(node, file, path = [])
      raise ContentError, "#{file}: #{path.join('.')} should hold keys" unless node.is_a?(Hash)

      node.each_with_object({}) do |(k, v), out|
        key = [*path, k.to_s]
        raise ContentError, "#{file}: #{key.join('.')}: keys are lower-case words" unless KEY.match?(key.join("."))

        case v
        when Hash then out.merge!(flatten(v, file, key))
        when String then out[key.join(".")] = v
        else raise ContentError, "#{file}: #{key.join('.')} is not text (quote it)"
        end
      end
    end

    # A backend of our own, not I18n's shared one: nothing else in the
    # process is changed, and i18n reads no files.
    def backend
      @backend ||= I18n::Backend::Simple.new.tap do |b|
        @sources.each_value { |s| s.each { |loc, texts| b.store_translations(loc.to_sym, nest(texts)) } }
      end
    end

    def nest(flat)
      flat.each_with_object({}) do |(key, text), root|
        *path, last = key.split(".").map(&:to_sym)
        node = path.inject(root) { |h, k| h[k].is_a?(Hash) ? h[k] : (h[k] = {}) }
        node[last] = text
      end
    end

    def lookup(key, locale, vars)
      parents = locale.split("-").then { |p| p.size.downto(1).map { |n| p.first(n).join("-") } }
      [*parents, DEFAULT].uniq.each do |loc|
        found = catch(:exception) { backend.translate(loc.to_sym, key, **vars) }
        # (given no values, i18n would show the %{name} itself)
        return found if found.is_a?(String) && !(vars.empty? && found.match?(/%\{\w+\}/))
      rescue I18n::ArgumentError
        next # (a value it names wasn't given, or it has no plural for this count)
      end
      nil
    end

    def fill(text, vars) = vars.empty? ? text : text.gsub(/%\{(\w+)\}/) { |m| vars.fetch(Regexp.last_match(1).to_sym, m).to_s }
  end
end
