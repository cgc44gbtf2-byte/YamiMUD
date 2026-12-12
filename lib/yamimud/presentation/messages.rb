# frozen_string_literal: true

module YamiMUD
  module Presentation
    # Message templates (1.0.0): the engine's own wording, which packs
    # (`message_template "id", "text"`) and builders (message_template
    # records in the Studio) may override. A template is text with
    #
    #   %{name}    a value the engine passes (missing values are empty)
    #   {@role}    a theme role, coloured for each viewer (Theme::ROLES)
    #   {red} ...  ordinary colour tags
    #
    # Precedence: the Studio's record, then the last pack's, then DEFAULTS.
    class Messages
      DEFAULTS = {
        # combat exchanges (Combat::Presentation#strike_messages), told to
        # the attacker (you), the defender (incoming) and onlookers (others).
        # Each line is coloured by its role (you_hit, hit_you, avoid, dim,
        # others, companion) for each reader; numbers, criticals and the
        # detailed mode's notes are added after it.
        #   %{attacker} %{attackers} (possessive) %{defender} %{action} (slash,
        #   bite...) %{severity} (grazes, wounds...) %{target} (who is hit, with
        #   the body part, from the reader's view) %{thing} (a shot from afar)
        "combat.hit.you" => "Your %{action} %{severity} %{target}.",
        "combat.hit.incoming" => "%{attackers} %{action} %{severity} %{target}!",
        "combat.hit.others" => "%{attackers} %{action} %{severity} %{target}.",
        "combat.hit.remote" => "%{thing} %{severity} %{target}.",
        "combat.hit.remote_incoming" => "%{thing} %{severity} %{target}!",
        "combat.avoid.you" => "%{defender} %{avoids} your %{action}.",
        "combat.avoid.incoming" => "You %{avoid} %{source}.",
        "combat.avoid.others" => "%{defender} %{avoids} %{source}.",
        "combat.miss.you" => "Your %{action} misses %{defender}.",
        "combat.miss.incoming" => "%{attackers} %{action} misses you.",
        "combat.miss.others" => "%{attackers} %{action} misses %{defender}.",
        "combat.cover.you" => "Your %{action} strikes cover.",
        "combat.cover.incoming" => "Your cover takes the blow.",
        "combat.cover.others" => "An attack strikes cover near %{defender}.",
        "combat.critical" => "critical!",
        "combat.compact.you" => "> %{defender} %{result}",
        "combat.compact.incoming" => "< %{attacker} %{result}",
        "combat.compact.others" => "%{attacker} > %{defender}: %{result}",
        # help's frame (Presentation::Help)
        "help.not_found" => "No help on '%{query}'. Try {@link}help search %{query}{x}, {@link}help topics{x} or {@link}help{x}.",
        "help.footer" => "{@dim}help <topic> | help search <words> | help topics | help <category>{x}",
        # preferences
        "prefs.set" => "{@good}%{name}{x} is now {@accent}%{value}{x}."
      }.freeze

      PLACEHOLDER = /%\{([a-z0-9_]+)\}/
      ROLE = /\{@([a-z_]+)\}/

      def self.check!(text)
        raise ValidationError, "a message is at most 2000 characters" if text.length > 2000
        raise ValidationError, "messages can't contain links ({send:...})" if text.match?(/\{\/?send/i)

        bad = text.scan(ROLE).flatten.uniq - Theme::ROLES.keys
        raise ValidationError, "unknown roles in a message: #{bad.join(', ')}" unless bad.empty?

        text
      end

      # A record's id for a template (record ids are identifiers: the dots
      # become underscores, so the record for combat.hit.you is combat_hit_you).
      def self.record_id(id) = id.to_s.tr(".", "_")

      def initialize(presentation)
        @p = presentation
      end

      def ids = DEFAULTS.keys.sort

      # The text in force for an id, and where it comes from.
      def template(id)
        id = id.to_s
        rec = @p.records.get("message_template", Messages.record_id(id))
        return [rec["text"].to_s, "studio"] if rec && rec["text"]

        d = @p.engine.content.get(:message_template, id)
        return [d[:text].to_s, "pack #{d.pack}"] if d

        [DEFAULTS[id], "engine"]
      end

      def text(id) = template(id).first

      # The template filled in, its {@role} tags kept (coloured later, for
      # each reader: combat lines go to many readers).
      def fill(id, vars = {})
        tpl = text(id) or return ""
        tpl.gsub(PLACEHOLDER) { (vars[Regexp.last_match(1).to_sym] || vars[Regexp.last_match(1)]).to_s }
      end

      # The template filled in, its roles in the viewer's theme (format:
      # a Format; without one, the default theme).
      def render(id, vars = {}, format: nil)
        tpl = text(id) or return ""
        theme = format ? format.style.theme : @p.theme(nil)
        tpl.gsub(ROLE) { theme[Regexp.last_match(1)].to_s }
           .gsub(PLACEHOLDER) { vars[Regexp.last_match(1).to_sym] || vars[Regexp.last_match(1)] || "" }
      end
    end
  end
end
