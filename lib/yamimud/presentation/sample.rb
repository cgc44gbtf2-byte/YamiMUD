# frozen_string_literal: true

module YamiMUD
  module Presentation
    # Sample output for the Studio's previews (1.0.0): a screen that shows
    # every theme role, a prompt filled with sample values, a message with
    # sample values. Made up, genre-neutral, and touching nothing.
    module Sample
      VALUES = {
        "combat" => "fighting", "target" => "{@warn}wounded{x}", "move" => "riding", "weapon" => "a plain sword",
        "effects" => "hidden", "companion" => "Rook {@good}ok{x}", "env" => "dusk, rain", "room" => "A Quiet Road",
        "exits" => "[n e s]"
      }.freeze
      MESSAGE_VARS = {
        "attacker" => "the bandit", "attackers" => "the bandit's", "defender" => "Rook", "target" => "Rook",
        "action" => "slash", "severity" => "wounds", "thing" => "The arrow", "avoid" => "dodge", "avoids" => "dodges",
        "source" => "the bandit's slash", "result" => "-12", "amount" => "12", "name" => "theme", "value" => "muted",
        "query" => "fishing", "text" => "Something happens.", "verb" => "slash", "verbs" => "slashes", "where" => "",
        "detail" => "", "mark" => ">", "note" => ""
      }.freeze

      module_function

      def screen(f)
        f.lines(
          f.header("Sample screen", "right side"), f.subheader("A subheading"),
          f.kv([["Label", f.c(:value, "a value")], ["Emphasis", f.c(:emphasis, "important")], ["Link", f.command("help topics")]]),
          "", f.table([["first", "12", f.status(true, "ready")], ["second", "3", f.status(false, "not yet")]],
                      headers: %w[Name Count State], align: %i[l r l]),
          "", "#{f.bar(42, 60, label: 'Health')}   #{f.bar(18, 60, label: 'Energy')}   #{f.bar(5, 60, label: 'Focus')}",
          "", f.success("Saved."), f.warning("This can't be undone."), f.error("That didn't work."), f.hint("A hint, dimmed."),
          "", f.subheader("Combat"),
          *[["you_hit", "Your slash wounds the bandit."], ["hit_you", "The bandit's slash wounds you!"],
            ["avoid", "You dodge the bandit's slash."], ["companion", "Rook's bite grazes the bandit."],
            ["others", "The guard's slash misses the thief."], ["critical", "critical!"], ["heal", "You recover 12."],
            ["status", "You are stunned."], ["defeat", "The bandit falls."]].map { |r, t| "  #{f.c(r, t)}" },
          f.divider
        )
      end

      def prompt(engine, tpl, f)
        res = sample_resources(engine, f)
        out = tpl.gsub(Prompt::SECTION) { Regexp.last_match(2) }
        out = out.gsub(Prompt::TOKEN) do
          name, arg = Regexp.last_match(1), Regexp.last_match(2)
          case name
          when "resources" then res.map { |r| "#{r[:abbrev]} #{r[:v]}/#{r[:m]}" }.join(" ")
          when "res", "max", "pct", "bar"
            r = res.find { |x| x[:id] == arg.to_s.downcase || x[:abbrev].casecmp?(arg.to_s) } || res.first
            { "res" => r[:v].to_s, "max" => r[:m].to_s, "pct" => "#{f.percent(r[:v], r[:m])}%" }[name] || f.bar(r[:v], r[:m], size: 8)
          when "mount" then "mount #{res.first[:abbrev]} 80%"
          else VALUES[name].to_s
          end
        end
        out.gsub(Messages::ROLE) { f.style.theme[Regexp.last_match(1)].to_s }
      end

      def sample_resources(engine, _f)
        rpg = engine.rpg
        if rpg.respond_to?(:resources?) && rpg.resources? && !rpg.defs.resources.empty?
          return rpg.defs.resources.values.first(3).each_with_index.map do |d, i|
            { id: d.id.to_s, abbrev: d.abbrev.to_s, v: [42, 18, 7][i], m: [60, 30, 20][i] }
          end
        end
        [{ id: "health", abbrev: "HP", v: 42, m: 60 }, { id: "energy", abbrev: "EN", v: 18, m: 30 }]
      end

      def message(tpl, vars, f)
        v = MESSAGE_VARS.merge(vars.transform_keys(&:to_s))
        tpl.gsub(Messages::ROLE) { f.style.theme[Regexp.last_match(1)].to_s }
           .gsub(Messages::PLACEHOLDER) { v[Regexp.last_match(1)].to_s }
      end
    end
  end
end
