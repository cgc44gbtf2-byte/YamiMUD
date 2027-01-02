# frozen_string_literal: true

module YamiMUD
  module Presentation
    # What a line of text is about (docs/PRESENTATION.md#what-a-line-is-about):
    # a quest, a companion, the weather. Whoever writes text says so for a
    # block; clients that can sort lines are told, everyone else reads the
    # same text in the same order as ever. No text is changed, nothing is
    # sent twice, and a line nobody labelled is a line like any other.
    #
    #   Presentation::Categories.about("quest") { character.send_text("...") }
    module Categories
      LIST = {
        "combat" => "Fights", "dialogue" => "What characters of the game say", "environment" => "Weather, places and what happens in them",
        "survival" => "Hunger, thirst, heat and what they do to you", "quest" => "Quests, achievements and progress", "loot" => "What you find, win and gather",
        "companion" => "Companions and pets", "vehicle" => "Mounts and vehicles", "economy" => "Trade, money and businesses",
        "faction" => "Factions, territories and wars", "system" => "The server itself", "communication" => "What people say"
      }.freeze
      # Never taken out of the running text by a client: one may have to act
      # on them.
      ALWAYS = %w[combat environment survival system].freeze

      # What a command's own answers are about, by the command, then by its
      # category. (Those of fights and talk are labelled line by line.)
      COMMANDS = { "quest" => "quest", "quests" => "quest", "achievements" => "quest", "achievement" => "quest", "talk" => "dialogue", "reputation" => "faction",
                   "weather" => "environment", "time" => "environment" }.freeze
      GROUPS = { "economy" => "economy", "companions" => "companion", "vehicles" => "vehicle", "extraction" => "loot", "warfare" => "faction", "territory" => "faction",
                 "property" => "economy" }.freeze

      KEY = :yamimud_line_about

      module_function

      # Everything written inside the block is about that. reply_to: whose
      # command it answers: their own copy is marked as an answer, which a
      # client always shows where it was asked.
      def about(id, reply_to: nil)
        was = Thread.current[KEY]
        Thread.current[KEY] = LIST.key?(id.to_s) ? [id.to_s, reply_to] : was
        yield
      ensure
        Thread.current[KEY] = was
      end

      def of_command(cmd) = COMMANDS[cmd.name] || GROUPS[cmd.category.to_s]

      # The label for a line to this person now ({"c" => "quest"}), or nil.
      def tag_for(character)
        id, to = Thread.current[KEY]
        return nil unless id

        out = { "c" => id == "communication" ? "chat" : id }
        out["r"] = true if to && to.equal?(character)
        out
      end

      # The same for GMCP clients, who read whole words.
      def gmcp(tag)
        out = { "category" => { "chat" => "communication", "staff" => "system", "ask" => "system", "prompt" => "system" }.fetch(tag["c"], tag["c"]) }
        out["kind"] = tag["k"] if tag["k"]
        out["channel"] = tag["ch"] if tag["ch"]
        out["reply"] = true if tag["r"]
        out
      end
    end
  end
end
