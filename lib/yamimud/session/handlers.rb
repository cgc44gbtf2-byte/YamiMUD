# frozen_string_literal: true

module YamiMUD
  class Session
    # Input handlers form a stack on each session. Each implements
    # `handle(session, line)` and optionally `enter`, `leave`, `resume` and
    # `prompt` (returning the prompt string or nil).
    module Handlers
    end
  end
end

require_relative "handlers/login"
require_relative "handlers/character_menu"
require_relative "handlers/character_creation"
require_relative "handlers/playing"
require_relative "handlers/text_editor"
require_relative "handlers/password_change"
