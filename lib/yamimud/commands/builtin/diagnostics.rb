# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # `sysdiag` and `netdiag` (docs/DIAGNOSTICS.md): what the server holds, what
      # changed since an earlier look, what should be gone, and how a
      # connection is doing. Administrators only.
      module DiagnosticsCommands
        PARTS = %w[memory garbage entities activity tasks listeners packs saving network].freeze

        module_function

        def register(r)
          opts = { capability: "admin", category: "admin", abbrev: false }
          r.register("sysdiag", **opts, usage: "sysdiag [#{PARTS.join(' | ')} | snapshot [name] | compare <name> [name] | history | tables | leaks]",
                                     help: "What the server holds and does, and what changed since an earlier look. 'sysdiag leaks' looks for what should be gone: it holds the game up for a moment.") { |ctx| diag(ctx) }
          r.register("netdiag", **opts, usage: "netdiag [<player or number> | slow | trouble]",
                                        help: "Connections: client, options, sizes, buffers and what went wrong. Nothing anyone types or is told is shown.") { |ctx| netdiag(ctx) }
        end

        def diag(ctx)
          d = ctx.engine.diagnostics
          word = ctx.arg(0).to_s.downcase
          case word
          when "" then ctx.reply(overview(ctx, d))
          when *PARTS then ctx.reply("{bwhite}#{word.capitalize}{x}\n#{lines(d.public_send(word == 'network' ? :network_summary : word))}")
          when "snapshot"
            name = d.take_snapshot(ctx.arg(1))
            ctx.reply("Kept as '#{name}'. 'sysdiag compare #{name}' shows what has changed since (#{d.snapshots.keys.join(', ')}).")
          when "compare" then compare(ctx, d)
          when "history" then history(ctx, d)
          when "tables"
            rows = d.largest_tables.map { |n, size| [n, size] }
            ctx.reply(rows.empty? ? "No part of the engine keeps a list of a hundred or more." : "{bwhite}The longest lists the engine keeps{x}\n#{Views.table(rows, %w[list entries], viewer: ctx.actor)}")
          when "leaks" then leaks(ctx, d)
          else ctx.usage!
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def value(v)
          case v
          when Hash then v.empty? ? "-" : v.first(14).map { |k, x| "#{k} #{x.is_a?(Hash) ? "(#{value(x)})" : x}" }.join(", ") + (v.size > 14 ? ", and #{v.size - 14} more" : "")
          when Array then v.empty? ? "-" : v.first(14).join(", ")
          when nil then "-"
          else v.to_s
          end
        end

        def lines(h) = h.map { |k, v| "  #{k.tr('_', ' ').ljust(18)} #{ANSI.escape(value(v))}" }.join("\n")

        def overview(ctx, d)
          o = d.overview
          m = o["memory"]
          e = o["entities"]
          l = o["listeners"]
          n = o["network"]
          s = o["saving"]
          t = o["tasks"]
          tm = t["timers"]
          ["{bwhite}Diagnostics{x} (up #{Views.duration(Time.now - ctx.engine.started_at)})",
           "  memory      #{m['rss_kb'].to_i / 1024} MB, heap #{m['heap_live']} objects (#{m['heap_used_percent']}% used), collected #{o['garbage']['runs']} times (#{o['garbage']['major']} full)",
           "  entities    #{e['total']}: #{e.except('total', 'online', 'linkdead').map { |k, v| "#{v} #{k}" }.join(', ')}; #{e['online']} online, #{e['linkdead']} without a connection",
           "  activity    #{o['activity'].map { |k, v| "#{v} #{k}" }.join(', ')}",
           "  tasks       #{t['waiting']} waiting; timers: #{tm['running']} running, #{tm['held']} held, #{tm['definitions']} defined",
           "  listeners   #{l['count']} on #{l['events']} events; triggers: #{l['triggers']['triggers']} (#{l['triggers']['broken']} broken, #{l['triggers']['off']} off); #{l['errors']} errors",
           "  packs       #{o['packs']['loaded']} loaded, #{o['packs']['definitions']} definitions, #{o['packs']['commands']} commands",
           "  saving      queue #{s['writer_queue']}, unsaved: #{s['dirty_characters']} characters, #{s['dirty_areas']} areas, #{s['documents_waiting']} documents; journal #{s['journal_bytes'] / 1024} KB#{' {red}(degraded){x}' if s['degraded']}",
           "  network     #{n['connections']} connections, #{n['output_waiting']} bytes waiting to go out, #{n['slow'].size} slow, #{n['trouble']} troubles",
           "'sysdiag <part>' tells more: #{PARTS.join(', ')}. 'sysdiag snapshot' and 'sysdiag compare' show what grows; 'sysdiag leaks' looks for what should be gone."].join("\n")
        end

        def compare(ctx, d)
          from = ctx.arg(1) || d.snapshots.keys.last or ctx.fail!("'sysdiag snapshot' first, and compare later.")
          r = d.compare(from, ctx.arg(2))
          return ctx.reply("Nothing has changed in #{Views.duration(r['seconds'])}.") if r["rows"].empty?

          rows = r["rows"].first(40).map { |k, a, b, diff| [k, a, b, (diff.positive? ? "+" : "") + (diff.is_a?(Float) ? diff.round(1) : diff).to_s] }
          ctx.reply("{bwhite}From #{from} to #{ctx.arg(2) || 'now'}{x} (#{Views.duration(r['seconds'])})\n#{Views.table(rows, %w[what before after change], viewer: ctx.actor)}#{"\n(the 40 largest changes of #{r['rows'].size})" if r['rows'].size > 40}")
        end

        KEPT = { "memory.rss_kb" => "memory KB", "memory.heap_live" => "objects", "entities.total" => "entities", "entities.online" => "online",
                 "tasks.waiting" => "tasks", "listeners.count" => "listeners", "network.connections" => "connections" }.freeze

        def history(ctx, d)
          return ctx.reply("The numbers are kept once an hour; there are none yet.") if d.history.empty?

          ctx.reply(Views.table(d.history.last(24).map { |h| [Time.at(h["at"]).strftime("%d %H:%M"), *KEPT.keys.map { |k| h[k] || "-" }] }, ["at", *KEPT.values], viewer: ctx.actor))
        end

        def leaks(ctx, d)
          Log.audit("DIAG LEAKS by #{ctx.actor.name}")
          r = d.leak_scan
          out = ["{bwhite}What is still in memory{x} (#{r['took_ms']} ms)"]
          if r["found"].empty? then out << "  {green}Nothing that should be gone.{x}"
          else
            r["found"].each do |f|
              out << "  {yellow}#{f['count']}{x} #{f['what']}: #{ANSI.escape(f['names'].join(', '))}#{', ...' if f['count'] > f['names'].size}#{" {dim}(#{f['note']}){x}" if f['note']}"
            end
          end
          out << "  objects: #{r['objects'].map { |k, v| "#{k} #{v}" }.join(', ')}"
          ctx.reply(out.join("\n"))
        end

        # -- connections --------------------------------------------------------------------------------

        def netdiag(ctx)
          d = ctx.engine.diagnostics
          word = ctx.arg(0).to_s
          list = d.connections
          case word.downcase
          when "", "slow", "trouble"
            list = list.select { |s| d.slow?(s) } if word.casecmp?("slow")
            list = list.reject { |s| s.connection.telnet.trouble.empty? } if word.casecmp?("trouble")
            return ctx.reply(word.empty? ? "Nobody is connected." : "None.") if list.empty?

            rows = list.sort_by(&:id).first(100).map do |s|
              r = d.connection_report(s)
              t = r["traffic"]
              [r["id"], r["who"] || "-", r["client"] || "-", r["transport"], r["state"] == "slow" ? "{yellow}slow{x}" : r["state"], r["size"] || "-", r["gmcp"] ? "gmcp" : "-", t["waiting"], r["trouble"].values.sum]
            end
            ctx.reply(Views.table(rows, %w[id who client over state size gmcp waiting trouble], viewer: ctx.actor) + "\n'netdiag <player or id>' tells all about one.")
          else
            s = word.match?(/\A\d+\z/) ? ctx.engine.sessions[word.to_i] : ctx.world.character(word)&.session
            s && s.connection.respond_to?(:traffic) or ctx.fail!("No such player or connection online.")
            ctx.reply(one_connection(d.connection_report(s)))
          end
        end

        def one_connection(r)
          t = r["traffic"]
          opts = ->(h) { %w[local remote].map { |k| (l = Array(h[k])).empty? ? nil : "#{k == 'local' ? 'server' : 'client'}: #{l.join(', ')}" }.compact.join("; ").then { |x| x.empty? ? "none" : x } }
          line = ->(k, v) { "  #{k.ljust(12)} #{v}" }
          ["{bwhite}Connection #{r['id']}{x}#{" of #{r['who']}" if r['who']} (#{r['doing']})",
           line.("state", "#{r['state'] == 'slow' ? '{yellow}slow{x}' : r['state']}, for #{Views.duration(r['since'])}, last heard from #{Views.duration(r['idle'])} ago"),
           line.("client", ANSI.escape("#{r['client'] || 'unknown'}#{" on #{r['terminal']}" if r['terminal']}, over #{r['transport']}#{' (encrypted)' if r['tls']}#{', the web client' if r['web_client']}")),
           line.("screen", "#{r['size'] || 'size not told'}, colors #{r['color']}, #{r['charset']}"),
           line.("options", opts.(r["options"])), line.("unanswered", opts.(r["unanswered"])),
           line.("protocols", [(r["gmcp"] ? "GMCP (#{r['gmcp_packages']} packages declared)" : "no GMCP"), ("MSDP" if r["msdp"]), ("MXP" if r["mxp"]), ("compressed" if r["mccp"])].compact.join(", ")),
           line.("traffic", "#{t['received']} bytes in, #{t['sent']} out"),
           line.("buffers", "out #{t['waiting']} waiting (most #{t['most_waiting']}, #{t['held']} held for saving), in #{t['input_waiting']} bytes and #{t['lines_waiting']} lines#{", #{t['dropped_lines']} lines dropped" if t['dropped_lines'].positive?}#{", {yellow}taking nothing for #{t['stuck_for']} s{x}" if t['stuck_for'] >= 1}"),
           line.("trouble", r["trouble"].empty? ? "none" : r["trouble"].map { |k, n| n > 1 ? "#{k} (#{n} times)" : k }.join("; "))].join("\n")
        end
      end
    end
  end
end
