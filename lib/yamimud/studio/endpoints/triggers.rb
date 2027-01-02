# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # Triggers, timers and conditions as they run (their definitions are
      # records: /api/record), and content as a file. Who may see and do what
      # is what the commands `trigger`, `timer`, `condition`, `export` and
      # `import` say.
      module Triggers
        ROUTES = [
          ["GET", "/api/triggers", :triggers], ["GET", "/api/trigger/words", :trigger_words],
          ["POST", "/api/trigger/preview", :trigger_preview], ["POST", "/api/trigger/switch", :trigger_switch, true],
          ["POST", "/api/trigger/reset", :trigger_reset, true], ["GET", "/api/trigger/trace", :trigger_trace],
          ["POST", "/api/trigger/trace", :trigger_trace_start], ["GET", "/api/timers", :timer_list],
          ["POST", "/api/timer/run", :timer_run, true], ["POST", "/api/condition/preview", :condition_preview],
          ["GET", "/api/export", :export_content], ["POST", "/api/import/plan", :import_plan], ["POST", "/api/import/apply", :import_apply, true]
        ].freeze

        def tc = YamiMUD::Commands::Builtin::TriggerCommands

        def triggers(ctx, p)
          sys = @engine.triggers
          q = p["q"].to_s.downcase
          rows = sys.all.select { |t| tc.may?(ctx, t.where) }
          rows = rows.select { |t| t.id.include?(q) || t.target.to_s.include?(q) || t.on == q } unless q.empty?
          out = page(p, rows.sort_by { |t| [t.target.to_s, t.on, -t.priority, t.id] }, default: 200)
          out["items"] = out["items"].map { |t| trigger_row(sys, t) }
          out
        end

        def trigger_row(sys, t)
          s = t.stats
          { "id" => t.id, "name" => t.data["name"], "where" => t.where, "on" => t.on, "target" => t.target, "order" => t.priority, "state" => t.error ? "broken" : (sys.on?(t) ? "on" : "off"),
            "error" => t.error, "off_by" => sys.off_since(t)&.fetch("by", nil), "owner" => t.owner, "ran" => s.fired, "refused" => s.refused, "skipped" => s.skipped, "errors" => s.errors,
            "last" => s.last&.round, "ms" => s.last_ms.round(3), "most_ms" => s.max_ms.round(3), "last_error" => s.last_error&.slice("text", "incident"), "record" => record_of(t) }.compact
        end

        # Where its record is edited (nil: a content pack's own).
        def record_of(t)
          return nil if t.where.to_s.start_with?("pack:")

          { "where" => t.where, "id" => t.id.split(":", 2).last }
        end

        def trigger!(ctx, p)
          t = @engine.triggers.find(str(p, "id").downcase) or raise NotFound, "no trigger #{p['id']}"
          raise PermissionDenied, t.id unless tc.may?(ctx, t.where)

          t
        end

        def trigger_words(_ctx, _p)
          { "events" => YamiMUD::Triggers::Events::LIST.map { |id, l| { "id" => id, "help" => l.first.help, "before" => l.first.before, "match" => YamiMUD::Triggers::Events.facts(id) } },
            "actions" => YamiMUD::Triggers::Actions::LIST.values.map { |k| { "usage" => k.usage, "help" => k.help, "before" => k.before, "person" => k.actor } },
            "conditions" => Conditions.all_kinds.map { |k| { "usage" => k.usage, "help" => k.help, "quiet" => k.quiet || false } },
            "targets" => YamiMUD::Triggers::TARGETS + %w[world], "downtime" => Timers::DOWNTIME }
        end

        # As whom: an admin may name a player in the game.
        def previewed_as(ctx, p)
          return nil if p["player"].to_s.empty?
          raise PermissionDenied, "previews for a player need admin" unless ctx.can?("admin")

          world.players.find { |c| c.name.casecmp?(p["player"].to_s) } or raise NotFound, "#{p['player']} is not in the game"
        end

        def trigger_preview(ctx, p)
          t = trigger!(ctx, p)
          who = previewed_as(ctx, p)
          { "id" => t.id, "lines" => @engine.triggers.preview(t, actor: who, room: who&.room).map { |l| ANSI.strip(l) } }
        end

        def trigger_switch(ctx, p)
          t = trigger!(ctx, p)
          on = p["on"] == true
          raise ValidationError, "it is switched off in its definition (enabled)" if on && !t.enabled?

          @engine.triggers.switch(t, on, by: ctx.account.name)
          trigger_row(@engine.triggers, t)
        end

        def trigger_reset(ctx, p)
          t = trigger!(ctx, p)
          { "id" => t.id, "forgotten" => @engine.triggers.reset!(t, actor: previewed_as(ctx, p)) }
        end

        def trigger_trace(ctx, _p)
          sys = @engine.triggers
          w = sys.watch_of("studio:#{ctx.account.name}") or return { "watching" => false, "lines" => [] }
          { "watching" => true, "what" => tc.trace_words(w.what), "left" => (w.until - sys.now).round, "dropped" => w.dropped,
            "lines" => w.lines.map { |at, text| { "at" => at.round(2), "text" => ANSI.strip(text) } } }
        end

        # {"trigger": id} | {"event": id} | {"room": id} | {"player": name} | {"all": true} | {"stop": true}
        def trigger_trace_start(ctx, p)
          sys = @engine.triggers
          account = "studio:#{ctx.account.name}"
          if p["stop"]
            sys.unwatch!(account)
            return { "watching" => false }
          end
          spec = if p["trigger"] then { "trigger" => trigger!(ctx, { "id" => p["trigger"] }).id }
                 elsif p["event"]
                   raise ValidationError, "there is no event #{p['event']}" unless YamiMUD::Triggers::Events.known?(p["event"])

                   { "event" => p["event"] }
                 elsif p["room"] then { "keys" => ["room:#{str(p, 'room').downcase}"] }
                 elsif p["player"] then { "actor" => previewed_as(ctx, p).id }
                 else
                   raise PermissionDenied, "watching everything needs admin" unless ctx.can?("admin")

                   {}
                 end
          spec["areas"] = world.areas.values.select { |a| world.can_build?(ctx.account, a) }.map(&:key) unless ctx.can?("admin")
          sys.watch!(account, nil, spec, minutes: (p["minutes"] || YamiMUD::Triggers::Tracing::DEFAULT_MINUTES).to_i, live: false)
          Log.audit("TRIGGER TRACE #{tc.trace_words(spec)} by #{ctx.account.name} (studio)")
          trigger_trace(ctx, p)
        end

        # -- timers and conditions --------------------------------------------------------------------------

        def timer_list(ctx, p)
          sys = @engine.timers
          live = sys.entries.group_by { |_, e| e["id"] }
          out = page(p, sys.definitions.select { |t| tc.may?(ctx, t.where) }.sort_by(&:id), default: 200)
          out["items"] = out["items"].map do |t|
            mine = Array(live[t.id])
            { "id" => t.id, "name" => t.data["name"], "where" => t.where, "target" => t.target, "seconds" => t.seconds, "repeats" => t.repeats?, "downtime" => t.downtime, "error" => t.error,
              "enabled" => t.enabled?, "record" => record_of(t),
              "on" => mine.first(50).map { |k, e| { "owner" => e["owner"], "in" => e["at"] && [e["at"] - sys.now, 0].max.round, "held" => e["left"]&.round, "ended" => e["done"] ? true : nil, "ran" => e["n"], "error" => sys.error_of(k)&.slice("text", "incident") }.compact },
              "count" => mine.size }.compact
          end
          out
        end

        def timer_run(ctx, p)
          sys = @engine.timers
          t = sys.definition(str(p, "id").downcase) or raise NotFound, "no timer #{p['id']}"
          raise PermissionDenied, t.id unless tc.may?(ctx, t.where)

          verb = str(p, "verb")
          raise BadRequest, "verb is start, stop, pause or resume" unless %w[start stop pause resume].include?(verb)

          owner = p["owner"].to_s.empty? ? nil : sys.resolve(p["owner"].to_s)
          ok = verb == "start" ? sys.start_timer(t.id, owner: owner) : sys.public_send("#{verb}_timer", t.id, owner: owner)
          Log.audit("TIMER #{t.id} #{verb.upcase} by #{ctx.account.name} (studio)") if ok
          { "id" => t.id, "done" => ok ? true : false }
        end

        def condition_preview(ctx, p)
          c = Conditions.compile(p["when"])
          who = previewed_as(ctx, p)
          r = @engine.conditions.ask(c, actor: who, room: p["room"] ? world.room(p["room"].to_s) : who&.room)
          { "text" => c.to_s, "met" => who ? r.met : nil, "parts" => who ? r.to_h : nil, "told" => who && !r.met ? @engine.conditions.refusal(r) || "You can't do that." : nil }.compact
        end

        # -- content as a file ---------------------------------------------------------------------------------

        def portable(ctx)
          raise PermissionDenied, "exporting and importing need admin" unless ctx.can?("admin")

          Building::Portable.new(@engine)
        end

        def export_content(ctx, p)
          format = (p["format"] || "json").to_s
          doc = portable(ctx).export(str(p, "what").split(/[\s,]+/), parts: p["parts"].to_s.split(/[\s,]+/).reject(&:empty?).then { |x| x.empty? ? nil : x })
          { "name" => "#{str(p, 'what').downcase.gsub(/[^a-z0-9]+/, '-').slice(0, 50)}.#{format == 'json' ? 'json' : 'yml'}", "text" => Building::Portable.write(doc, format), "needs" => doc["needs"] }
        end

        def import_document(ctx, p)
          sys = portable(ctx)
          doc = Building::Portable.read(str(p, "text"))
          rename = p["rename"].is_a?(Hash) ? p["rename"].reject { |_, v| v.to_s.empty? } : {}
          [sys, sys.plan(doc, mode: (p["mode"] || "new").to_s, rename: rename, by: ctx.account.name.downcase)]
        end

        def import_plan(ctx, p) = import_document(ctx, p)[1].to_h

        def import_apply(ctx, p)
          sys, plan = import_document(ctx, p)
          r = sys.apply!(plan, by: ctx.account.name.downcase, source: "the Studio")
          Log.audit("IMPORT by #{ctx.account.name} (studio): #{r.inspect}")
          r
        end
      end
    end
  end
end
