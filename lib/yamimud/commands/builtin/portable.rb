# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # `export` and `import` (docs/PORTABLE.md): world content as a file in
      # data/exports. Administrators only. An import is looked at first and
      # done only when asked with `apply`.
      module PortableCommands
        EXPORT_USAGE = "export <area:key | zone:key | records:type | record:type:id> ... [only <rooms,npcs,items,vehicles,resets or record types>] [as <file.json|.yml>]"
        IMPORT_USAGE = "import [<file> [skip | replace] [as <new area key>] | apply <file> [skip | replace] [as <new area key>]]"

        module_function

        def register(r)
          opts = { capability: "admin", category: "building", abbrev: false }
          r.register("export", **opts, usage: EXPORT_USAGE, help: "Write areas, zones or records to a file, without anything about people.") { |ctx| export(ctx) }
          r.register("import", **opts, usage: IMPORT_USAGE, help: "See what a content file would change, and bring it in: all of it or nothing.") { |ctx| import(ctx) }
        end

        def export(ctx)
          ctx.require_args!
          words = ctx.argv.map(&:downcase)
          file = words.include?("as") ? words.slice!(words.index("as")..)[1] : nil
          parts = words.include?("only") ? words.slice!(words.index("only")..).drop(1).join(",").split(",").reject(&:empty?) : nil
          what = words.map { |w| w.include?(":") || w == "terrains" ? w : "area:#{w}" }
          sys = YamiMUD::Building::Portable.new(ctx.engine)
          doc = sys.export(what, parts: parts)
          file ||= "#{what.first.tr(':', '-')}.json"
          name = sys.save_file(doc, file)
          Log.audit("EXPORT #{what.join(' ')} to #{name} by #{ctx.actor.name}")
          c = doc["content"]
          held = [[c["areas"], "area"], [c["zones"], "zone"]].filter_map { |l, w| "#{l.size} #{w}#{'s' if l.size != 1}" if l }
          held << "#{c['areas'].sum { |a| Array(a['rooms']).size }} rooms" << "#{c['areas'].sum { |a| Array(a['prototypes']).size }} prototypes" if c["areas"]
          recs = (c["areas"].to_a.map { |a| a["records"].to_h } + [c["records"].to_h]).sum { |h| h.values.sum(&:size) }
          held << "#{recs} records" if recs.positive?
          need = doc["needs"].map { |k, v| "#{v.is_a?(Hash) ? v.values.sum(&:size) : v.size} #{k}" }
          ctx.reply(["Written to data/exports/#{name}: #{held.join(', ')}.", ("Left out: #{doc['made']['left_out']}." if doc["made"]["left_out"]),
                     ("It needs, where it is read in: #{need.join(', ')}." unless need.empty?)].compact.join("\n"))
        rescue ValidationError => e
          ctx.fail!(e.message.sub(/\A./, &:upcase))
        end

        def import(ctx)
          sys = YamiMUD::Building::Portable.new(ctx.engine)
          words = ctx.argv.map(&:downcase)
          if words.empty?
            rows = sys.files.map { |f| [f["name"], "#{(f['bytes'] / 1024.0).ceil} KB", Time.at(f["at"]).strftime("%Y-%m-%d %H:%M")] }
            return ctx.reply(rows.empty? ? "There are no files in #{sys.dir}." : "{bwhite}Files in data/exports{x}\n#{Views.table(rows, %w[file size written], viewer: ctx.actor)}\n'import <file>' shows what one would change.")
          end
          apply = words.first == "apply" && words.shift
          file = words.shift or ctx.usage!
          as = words.include?("as") ? words.slice!(words.index("as")..)[1] : nil
          mode = words.shift || "new"
          ctx.usage! unless words.empty? && YamiMUD::Building::Portable::MODES.key?(mode)
          doc = sys.read_file(file)
          names = {}
          if as
            keys = doc.dig("content", "areas").to_a.filter_map { |a| a["key"] if a.is_a?(Hash) }
            ctx.fail!("'as' needs a file with one area (this one has #{keys.size}).") unless keys.size == 1
            names = { keys.first => as }
          end
          plan = sys.plan(doc, mode: mode, rename: names, by: ctx.account&.name.to_s.downcase)
          return ctx.reply(plan_text(plan, file, mode, as)) unless apply

          r = sys.apply!(plan, by: ctx.account&.name.to_s.downcase, source: file)
          Log.audit("IMPORT #{file} (#{mode}) by #{ctx.actor.name}: #{r.inspect}")
          ctx.reply("{green}#{file} is in the game{x}: #{r['new']} new, #{r['replaced']} replaced, #{r['left']} left as they were." +
                    (r["areas"].empty? ? "" : " Each area has a revision ('revision list #{r['areas'].keys.first}')."))
        rescue ValidationError => e
          ctx.fail!(e.message.sub(/\A./, &:upcase))
        end

        def plan_text(plan, file, mode, as)
          out = ["{bwhite}#{file}{x}: #{plan.news.size} new, #{plan.sames.size} the same, #{plan.conflicts.size} different"]
          out.concat(plan.errors.first(20).map { |e| "  {red}error{x}   #{ANSI.escape(e)}" })
          out.concat(plan.warnings.first(12).map { |w| "  {yellow}warning{x} #{ANSI.escape(w)}" })
          out.concat(plan.conflicts.first(30).map { |c| "  {yellow}~{x} #{c.what} #{c.id}#{" {dim}(#{ANSI.escape(c.detail)}){x}" unless c.detail.to_s.empty?}" })
          out << "  ... and #{plan.conflicts.size - 30} more that differ" if plan.conflicts.size > 30
          out.concat(plan.news.first(30).map { |c| "  {green}+{x} #{c.what} #{c.id}" })
          out << "  ... and #{plan.news.size - 30} more that are new" if plan.news.size > 30
          word = [file, (mode unless mode == "new"), ("as #{as}" if as)].compact.join(" ")
          out << if !plan.errors.empty? then "It cannot be brought in as it is."
                 elsif plan.nothing? then "There is nothing in it that is not here already."
                 elsif plan.ok? then "Nothing has been changed yet. 'import apply #{word}' brings it in, all of it or nothing."
                 else "Some of it differs from what is here. 'import #{file} skip' leaves those alone, 'import #{file} replace' takes the file's."
                 end
          out.join("\n")
        end
      end
    end
  end
end
