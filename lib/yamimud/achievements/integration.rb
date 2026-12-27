# frozen_string_literal: true

module YamiMUD
  module Achievements
    # How the system hears the rest of the engine, and what it tells
    # clients (mixed into Achievements::System).
    #
    # It subscribes only to the events its definitions use, after every
    # other handler, and never cancels one. GMCP: Achievements.Summary and
    # Achievements.Titles (at login and when they change),
    # Achievements.Earned, Achievements.Progress (at each quarter of the
    # way), Achievements.Season.
    module Integration
      OWNER = :achievements

      def subscribe!
        ev = @engine.events
        @defs.events.each_key do |name|
          ev.subscribe(name.to_sym, owner: OWNER, priority: -80) { |e| guarded("achievements #{name}") { on_tracked(name, e) } }
        end
        ev.subscribe(:stat_changed, owner: OWNER, priority: -80) { |e| guarded("achievements stat") { on_stat(e) } }
        ev.subscribe(:character_login, owner: OWNER, priority: -80) { |e| guarded("achievements login") { on_login(e[:character]) } }
        ev.subscribe(:character_logout, owner: OWNER, priority: 80) { |e| guarded("achievements logout") { on_logout(e[:character]) } }
        %i[reputation_changed war_member_joined war_member_left equipment_rank_changed].each do |name|
          ev.subscribe(name, owner: OWNER, priority: -80) { |e| guarded("achievements #{name}") { on_standing(e[:actor] || e[:character]) } }
        end
        ev.subscribe(:war_rank_changed, owner: OWNER, priority: -80) do |e|
          guarded("achievements war rank") { on_standing(world.find(e[:character_id].to_s)) }
        end
        ev.subscribe(:war_achievement, owner: OWNER, priority: -80) { |e| guarded("achievements war") { on_war_achievement(e) } }
      end

      def unsubscribe! = @engine.events.unsubscribe_owner(OWNER)

      def on_stat(e)
        c = e[:entity]
        return unless c.is_a?(Character)

        sid = e[:stat].to_s
        if (ids = @defs.by_stat[sid])
          cdoc = doc_for(c)
          ids.each { |aid| consider!(c, @defs.achievement(aid), cdoc) }
        end
        sample!(c, stat: sid) if @defs.boards_by_stat[sid]
      end

      def on_login(c)
        return unless active? && c.is_a?(Character)

        doc_for(c)
        settle!(c)
        apply_title_effects(c)
        check!(c)
        sample!(c)
        refresh_protocol(c)
      end

      def on_logout(c)
        return unless active? && c.is_a?(Character)

        sample!(c)
        @progress_seen.delete(c.id)
      end

      # Something a title or an achievement may hang on has changed.
      def on_standing(c)
        return unless c.is_a?(Character) && c.world

        check!(c)
        sample!(c, only: "equipment")
      end

      # The warfare system's own outcomes name achievements: one defined
      # here under the same id is awarded.
      def on_war_achievement(e)
        c = e[:character]
        adef = @defs.achievement(e[:achievement]) or return
        earn!(c, adef, force: true) if c.is_a?(Character)
      end

      # -- protocol --------------------------------------------------------------------------------

      def register_gmcp
        %w[Achievements.Summary Achievements.Earned Achievements.Progress Achievements.Titles Achievements.Season].each { |n| @engine.register_gmcp_package(n, owner: :achievements) { active? && policy("protocol") != false } }
      end

      def gmcp(c, pkg, data)
        return unless c && policy("protocol") != false && c.respond_to?(:session) && (s = c.session) && s.respond_to?(:gmcp)

        YamiMUD.best_effort("achievements: gmcp") { s.gmcp(pkg, data) }
      end

      def season_view
        s = @state["season"]
        s ? { "id" => s["id"], "name" => s["name"], "key" => s["key"], "started" => s["started"], "ends" => s["ends"] } : { "id" => nil }
      end

      def refresh_protocol(c)
        cdoc = doc_for(c)
        gmcp(c, "Achievements.Summary", summary_view(c, cdoc))
        gmcp(c, "Achievements.Season", season_view)
        refresh_titles_protocol(c)
      end

      def refresh_titles_protocol(c)
        return unless c

        t = equipped_title(c)
        gmcp(c, "Achievements.Titles", { "equipped" => t&.id, "name" => decorated_name(c, color: false),
                                         "titles" => held_titles(c).map { |d, e| title_view(d, e) } })
      end
    end
  end
end
