# frozen_string_literal: true

module YamiMUD
  # Gems the engine can use but never needs (1.0.30). The server runs on
  # Ruby's standard library alone; a feature that would like a gem asks here
  # and carries on without it when it isn't installed.
  #
  #   OptionalGem.available?("kramdown")   # => false where it isn't installed
  #   OptionalGem.require!("kramdown", "rake docs:html")   # => LoadError saying how to install it
  #
  # Thread-safety: a gem is looked for once and the answer kept; call it from
  # the main thread (nothing in the engine asks from another).
  module OptionalGem
    # What each gem is for, and the Bundler group it is in (Gemfile).
    PURPOSES = {
      "i18n" => ["translations (localization.locale)", "localization"],
      "kramdown" => ["Markdown as HTML", "presentation"],
      "rouge" => ["syntax highlighting", "presentation"]
    }.freeze

    @found = {}

    module_function

    # Whether the gem could be loaded (it is loaded if so).
    #
    # name:: the gem's name, which is also what is required.
    #
    # Returns true or false; never raises for a gem that isn't there.
    def available?(name)
      found = OptionalGem.instance_variable_get(:@found)
      return found[name] if found.key?(name)

      found[name] = begin
        require name
        true
      rescue LoadError
        false
      end
    end

    # The same, for a tool that can't do without it.
    #
    # Raises LoadError naming the gem, what wanted it and how to install it.
    def require!(name, wanted_by)
      return true if available?(name)

      purpose, group = PURPOSES[name]
      raise LoadError, "#{wanted_by} needs the #{name} gem#{" (#{purpose})" if purpose}: " \
                       "#{group ? "bundle config set --local with #{group} && bundle install" : 'bundle install'} (docs/DEVELOPMENT.md)"
    end

    # Forgets what was found (tests).
    def reset! = OptionalGem.instance_variable_get(:@found).clear
  end
end
