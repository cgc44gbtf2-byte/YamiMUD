# frozen_string_literal: true

module YamiMUD
  module Presentation
    # The HUD (1.0.0, docs/PRESENTATION.md#hud): who and where you are, and
    # what matters right now, in text any client shows. 'hud' prints it;
    # 'display hud compact|full' puts it above the prompt.
    #
    # It is built from the prompt's tokens (Presentation::Prompt), so it
    # sees exactly what the prompt sees: resources from the game's own
    # definitions, an opponent only as far as combat lets the player
    # perceive them, the rider's mount or vehicle on its own resources,
    # companions by their own condition. Only sections with something to
    # show appear: no combat line out of combat, no mount line on foot.
    #
    #   compact: one line (name, place, resources, combat, mount)
    #   full:    a block: the same, plus states, companions, party,
    #            equipment ranks, active sets and load
    class Hud
      def initialize(presentation)
        @p = presentation
        @engine = presentation.engine
        @prompt = Prompt.new(presentation)
      end

      # One line, for above the prompt. Resources are the prompt's own (it
      # shows them right below): the line doesn't repeat them.
      def line(char, f)
        parts = [f.c(:accent, char.name)]
        parts << ANSI.strip(char.room.name) if char.room
        if !(fight = tok("combat", char, f)).empty?
          t = tok("target", char, f)
          parts << f.c(:hostile, t.empty? ? fight : "#{fight}: #{t}")
        end
        mv = tok("move", char, f)
        parts << mv unless mv.empty?
        f.truncate(parts.join(f.c(:dim, f.separator)), f.width) # (never wider than the screen)
      end

      # The whole HUD: name and place, then only the sections that apply.
      def block(char, f)
        rows = []
        rows << ["Location", ANSI.strip(char.room.name)] if char.room
        rows.concat(resource_rows(char, f))
        fight = tok("combat", char, f)
        unless fight.empty?
          t = tok("target", char, f)
          rows << ["Combat", t.empty? ? fight : "#{fight} #{f.c(:dim, '·')} #{t}"]
        end
        st = tok("effects", char, f)
        rows << ["States", st] unless st.empty?
        mv = tok("move", char, f)
        unless mv.empty?
          m = tok("mount", char, f).strip
          rows << ["Riding", m.empty? ? mv : "#{mv} #{f.c(:dim, '·')} #{m}"]
        end
        comp = tok("companion", char, f)
        rows << ["Companions", comp] unless comp.empty?
        party = party_line(char)
        rows << ["Party", party] if party
        rows.concat(gear_rows(char, f))
        f.lines(f.header(char.name, "HUD"), f.kv(rows))
      end

      private

      # Each resource the game shows in prompts, as a bar in its own role
      # when the game names it so (health, stamina, energy), else by fullness.
      def resource_rows(char, f)
        rpg = @engine.rpg
        ids = YamiMUD.best_effort("hud resources") { @prompt.send(:prompt_ids, char) } || []
        ids.map do |id|
          d = rpg.defs.resource(id)
          v = rpg.resource_value(char, id).to_f
          m = rpg.resource_max(char, id).to_f
          role = Theme::ROLES.key?(id.to_s) ? id.to_s : nil
          [d.name, f.bar(v, m, size: 12, role: role && v < m * 0.33 ? :bad : role)]
        end
      end

      def tok(name, char, f) = YamiMUD.best_effort("hud #{name}") { @prompt.value(name, char, f) }.to_s

      def party_line(char)
        ps = @engine.respond_to?(:parties) ? @engine.parties : nil
        return nil unless ps.respond_to?(:party_of)

        pt = YamiMUD.best_effort("hud party") { ps.party_of(char) } or return nil
        n = pt.respond_to?(:members) ? Array(pt.members).size : nil
        name = pt.respond_to?(:name) ? pt.name : "a party"
        n ? "#{name} (#{n})" : name.to_s
      end

      # Equipment ranks, active sets and load, where the game has them.
      def gear_rows(char, f)
        g = @engine.gear
        return [] unless g.respond_to?(:enabled?) && g.enabled?

        rows = []
        YamiMUD.best_effort("hud ranks") do
          g.ranks(char).each do |tid, i|
            t = g.defs.rank(tid) or next
            next unless i["rank"]

            rows << [t.name.to_s.match?(/rank\z/i) ? t.name : "#{t.name} rank", g.rank_name(t, i["rank"])]
          end
        end
        YamiMUD.best_effort("hud sets") do
          sets = g.active_sets(char).map { |sid, i| "#{g.defs.set(sid)&.name || sid} #{i['count']}/#{i['max']}" }
          rows << ["Sets", sets.join(", ")] unless sets.empty?
        end
        YamiMUD.best_effort("hud load") do
          e = g.encumbrance(char)
          rows << ["Load", "#{f.fmt_num(e['weight'])}/#{f.fmt_num(e['capacity'])} #{e['state_name']}"] if e
        end
        rows
      end
    end
  end
end
