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

      # (1.0.0) More sample screens for the Studio: the game's own screens
      # laid out by the same formatter, with made-up values (touching
      # nothing). Each takes the preview's theme, width, character set,
      # screen-reader mode and detail.
      SCREENS = %w[character equipment item room room_sections combat hud].freeze

      def sample_screen(name, f)
        case name.to_s
        when "character" then character(f)
        when "equipment" then equipment(f)
        when "item" then item(f)
        when "room" then room(f, sections: false)
        when "room_sections" then room(f, sections: true)
        when "combat" then combat(f)
        when "hud" then hud(f)
        else raise ValidationError, "sample screens: #{SCREENS.join(', ')}"
        end
      end

      def character(f)
        cats = [["Physical", [%w[STR Strength 188 A+ 180 8 6], %w[SPD Speed 138 B+ 140 -2 4], %w[DUR Durability 214 S 214 0 6]]],
                ["Sensory", [%w[REF Reflexes 150 A 150 0 5], %w[PER Perception 121 B+ 120 1 4]]]]
        rows = cats.flat_map do |cat, list|
          [["", f.subheader(cat), "", "", "", ""]] + list.map do |ab, name, v, rank, nat, mod, tier|
            [f.c(:dim, ab), "  #{name}", v, f.tier(rank, tier.to_i), nat, mod.to_i.zero? ? f.c(:dim, "-") : f.signed(mod.to_i)]
          end
        end
        f.lines(f.header("Statistics of Marla"), f.table(rows, headers: %w[Abbr Statistic Value Rank Natural Mods], align: %i[l l r l r r], wrap: false),
                "", f.hint("'stats <statistic>' for where a value comes from."))
      end

      def equipment(f)
        rows = [["<head>", f.tier("a horned helm", 2)], ["<chest>", "a mail hauberk #{f.c(:positive, '+2')}"],
                ["<primary hand>", "#{f.tier('a steel sword', 1)} (glowing faintly) #{f.c(:positive, '+2')} #{f.c(:dim, '[1/1]')}"],
                ["<secondary hand>", "a round shield (worn)"]]
        f.lines(f.header("Equipment", "4 of 18 slots"), f.table(rows.map { |a, b| [f.c(:label, a), b] }), "",
                "Sets: #{f.c(:accent, 'Ironclad')} 2/4 #{f.c(:dim, '(1 of 3 bonuses)')}", "",
                "Armor rank: Iron  #{f.c(:dim, 'score 38.3, Steel at 45')}", "",
                "Carrying 20 of 100 (19.8 worn): Unencumbered.  #{f.bar(20, 100).split.first}")
      end

      def item(f)
        f.lines(f.header(f.tier("a steel sword", 1)), "  Exceptional, #{f.tier('Uncommon', 1)}, Weapons, sword",
                "  made of Steel", "  weight 3, volume 2", "  condition: Pristine (240/240)  #{f.bar(240, 240, size: 8).split.first}",
                "  worn on: primary hand, or secondary hand", "  requires: strength 5+",
                "", f.section("Attacks", ["  slash: #{f.c(:physical, '4.6-10.35 slashing')}; reach 1, interval 2", "  one-handed"]),
                "", f.section("Bonuses", ["  #{f.signed(5.75)} strength  #{f.c(:dim, 'base +2.3, Sharpen x2 +2.3, a ruby +1.15')}",
                                          "  #{f.signed(-1)} speed  #{f.c(:dim, 'when encumbered')}"]),
                "", f.section("Upgrades", ["  enhanced: Sharpen 2", "  sockets: 1 gem (a ruby)",
                                           "  enhancement capacity: 3/3  #{f.progress(3, 3, size: 8, role: :accent).split.first}"]),
                "", f.section("Rank", ["  weapon rank: Iron #{f.c(:dim, '(score 36.2)')}"]))
      end

      def room(f, sections:)
        title = f.c(:heading, "A Wolf Den Clearing")
        desc = "Pine needles and old bones. Something has made a bed of the bracken under the largest tree."
        exits = "#{f.c(:label, 'Exits:')} #{%w[east north].map { |e| f.c(:exit, e) }.join(' ')}"
        unless sections
          return f.lines(f.c(:subheading, "A Wolf Den Clearing"), f.wrap(desc), f.c(:dim, "A cold wind stirs the pines."),
                         "{green}Exits: east north{x}", "  a battered shield", "{bwhite}Marla is here.{x}", "{yellow}A wolf cub is here.{x}")
        end
        f.lines("#{title}  #{f.c(:dim, 'Kennels and Workshop')}", f.wrap(desc), f.c(:dim, "A cold wind stirs the pines."), "",
                f.section("Players", ["  {bwhite}Marla is here.{x}"]),
                f.section("Others", ["  {yellow}A grey wolf is here.{x}"]),
                f.section("Companions", ["  {yellow}A wolf cub is here.{x} #{f.c(:friendly, '(yours)')}"]),
                f.section("Objects", ["  a battered shield"]), exits)
      end

      # (1.0.12) The combat feed in each mode, as players read it: the same
      # made-up fight (a party against a sand wyrm), told compact, standard,
      # cinematic and detailed, with a boss banner and the HUD line.
      def combat(f)
        r = CombatText::Reader.new(mode: "standard", unicode: f.style.unicode, sr: f.sr?, width: f.width, filters: {})
        tag = ->(text) { CombatText.glyphs(text, r).gsub(Messages::ROLE) { f.style.theme[Regexp.last_match(1)].to_s } }
        w = [[f.width, 30].max, 46].min
        title = "WORLD BOSS: THE SAND WYRM"
        banner = if f.sr?
                   ["#{title}.", "Health 40%", "Phase II — Enraged", "Target Kael"]
                 else
                   ["{@boss}#{r.rule(4)} #{title} #{r.rule([w - title.length - 6, 3].max)}{x}",
                    "{@label}Health   {x} [#{CombatText.bar(40, 20, r)}] 40%", "{@label}Phase    {x} II — Enraged",
                    "{@label}Target   {x} Kael", "{@boss}#{r.rule(w)}{x}"]
                 end
        standard = ["{@ally}Kael slashes the sand wyrm across the flank.{x}", "  {!result} {@ally}27 slashing damage{x}",
                    "{!ability} {@ability}TECHNIQUE — RIVING CUT{x}", "{@you_hit}You carve a devastating arc through the sand wyrm's flank.{x}",
                    "  {!result} {@dmg_out}84 slashing damage{x} {@critical}[CRITICAL]{x}",
                    "{!telegraph} {@telegraph}THE SAND WYRM — DEVOUR{x}", "{@enemy_ability}The sand wyrm opens its jaws as the ground trembles.{x}",
                    "  {@warn}Incoming area attack!{x} {@dim}(2s, can be interrupted){x}",
                    "{@hit_you}The sand wyrm's Devour crushes your legs!{x}", "  {!result} {@dmg_in}31 blunt damage{x} {@absorb}(65 absorbed){x}",
                    "{!party} {@ally}Party damage: 186{x}", "  {@dim}Kael: 84 | Vex: 42 | Darius: 60{x}",
                    "{!fade} {@status}Fortified fades.{x}", "{!victory} {@reward}VICTORY — The sand wyrm is defeated!{x}"]
        compact = ["{@you_hit}> the sand wyrm -84!{x}", "{@hit_you}< the sand wyrm -31{x}", "{@others}Kael > the sand wyrm: hit{x}",
                   "{!telegraph} {@telegraph}the sand wyrm: Devour{x} {@warn}(area){x}"]
        detailed = ["{@you_hit}Your slash cuts the sand wyrm's flank.{x}", "  {!result} {@dmg_out}18 slashing damage{x} {@dim}[hit 72%, 22 before armour]{x}",
                    "    {@dim}base 9 (a steel sword) · +60% strength · ×1.5 critical{x}", "    {@dim}= 22 · prevented 4 → 18{x}"]
        technical = ["  {!result} {@dmg_out}18 slashing damage{x} {@dim}[hit 72%, crit 8%, slashing 18, prevented 4]{x}"]
        fit = ->(l) { f.wrap(tag.(l.lstrip), indent: 2 + l[/\A */].size) }
        f.lines(f.header("Combat", "each mode"), *banner.map(&tag), "", f.subheader("standard"), *standard.map(&fit),
                "", f.subheader("compact"), *compact.map(&fit), "", f.subheader("detailed"), *detailed.map(&fit),
                "", f.subheader("technical"), *technical.map(&fit),
                "", f.subheader("cinematic"), fit.('{@you_hit}{!crit} In aether form, you carve a devastating arc through the sand wyrm in the sandstorm.{x}'),
                "", f.subheader("HUD line (combat hud on)"),
                f.truncate("  #{tag.("#{f.sr? ? 'Combat: ' : (f.style.unicode ? '⚔ ' : '> ')}{@boss}The sand wyrm{x} #{CombatText.bar(40, 10, r)} 40% II — Enraged {@dim}|{x} {@status}Fortified 12s, Bleeding 6s x2{x}")}", f.width))
      end

      def hud(f)
        line = [f.c(:accent, "Marla"), "A Wolf Den Clearing", "HP 42/60 STA 18/30", f.c(:hostile, "fighting: a bandit: wounded"),
                "riding a black warhorse"].join(f.c(:dim, f.separator)).then { |l| f.truncate(l, f.width) }
        f.lines(f.subheader("HUD line (display hud compact)"), line, "",
                f.header("Marla", "HUD"), f.kv([["Location", "A Wolf Den Clearing"], ["Health", f.bar(42, 60, size: 12)],
                                                ["Stamina", f.bar(18, 30, size: 12)], ["Combat", "fighting · a bandit: wounded"],
                                                ["Riding", "riding a black warhorse"], ["Companions", "cub 100%"],
                                                ["Armor rank", "Iron"], ["Sets", "Ironclad 2/4"], ["Load", "20/100 Unencumbered"]]))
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
