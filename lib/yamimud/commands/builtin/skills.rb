# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Skills (1.0.0, docs/SKILLS.md). Names from rpg.skill_commands.
      #
      #   skills [<category>]                 what you know and can use, by category
      #   skill <name> | tree [<name>] | progress | requirements <name>
      #   abilities | techniques | spells [all]
      #   train [<skill or technique>]         at a trainer here (what they teach, with costs)
      #   learn <technique | book or scroll>
      #   practice <skill>                     with training equipment here, or alone if the skill allows
      #   masteries                            skills mastered, specializations
      #   teach <who> <skill>                  teach another player what you know
      module SkillCommands
        module_function

        NAMES = %w[skills skill abilities techniques spells train learn practice masteries teach].freeze

        def register(r, names = {})
          nm = ->(k) { (names[k] || k).to_s }
          al = ->(k) { Array(names["#{k}_aliases"]).map(&:to_s) }
          reg = ->(k, usage, help, &blk) { r.register(nm.(k), aliases: al.(k), priority: 20, category: "character", usage: usage, help: help, &blk) }
          reg.("skills", "#{nm.('skills')} [<category>]",
               "Your skills by category: rank, proficiency, and whether learned or only lent to you for now.") { |ctx| skills(ctx) }
          reg.("skill", "#{nm.('skill')} <name> | #{nm.('skill')} tree [<name>] | #{nm.('skill')} progress | #{nm.('skill')} requirements <name>",
               "One skill in full (rank, progress, sources, techniques, specializations, passive effects); the tree of " \
               "skills and branches; progress towards the next ranks; what learning a skill needs.") { |ctx| skill(ctx) }
          # (1.0.16) 'abilities aliases' / 'techniques aliases': with their shortcuts
          reg.("abilities", "#{nm.('abilities')} [all | aliases]", "Your abilities: learned, available and (with 'all') locked; 'aliases': every technique with its shortcuts.") { |ctx| ctx.arg(0)&.downcase == "aliases" ? aliases(ctx) : techniques(ctx, "ability") }
          reg.("techniques", "#{nm.('techniques')} [all | aliases]", "Your techniques of every kind: learned, available and (with 'all') locked; 'aliases': with their shortcuts.") { |ctx| ctx.arg(0)&.downcase == "aliases" ? aliases(ctx) : techniques(ctx, nil) }
          reg.("spells", "#{nm.('spells')} [all]", "Your spells: learned, available and (with 'all') locked.") { |ctx| techniques(ctx, "spell") }
          reg.("train", "#{nm.('train')} [<skill or technique>]",
               "With a trainer here: what they teach and for what, or train a skill or learn a technique from them.") { |ctx| train(ctx) }
          reg.("learn", "#{nm.('learn')} <technique | book or scroll>", "Learn a technique open to you, or study a book or scroll you carry.") { |ctx| learn(ctx) }
          reg.("practice", "#{nm.('practice')} <skill>", "Practise a skill with training equipment here (or alone, where the skill allows).") { |ctx| practice(ctx) }
          reg.("masteries", nm.("masteries"), "The skills you have mastered and the specializations you have learned.") { |ctx| masteries(ctx) }
          reg.("teach", "#{nm.('teach')} <who> <skill>", "Teach another player here some of a skill you know well.") { |ctx| teach(ctx) }
        end

        def lib(ctx)
          l = ctx.engine.rpg
          ctx.fail!("This game has no skills.") unless l.enabled? && l.skills?
          ctx.fail!("Only characters have skills.") unless ctx.actor.is_a?(Character)
          l.ensure_stats(ctx.actor)
          l
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def fmt(ctx) = ctx.engine.presentation.format_for(ctx.session || ctx.actor)
        def n(v) = v.to_f == v.to_f.round ? v.to_f.round.to_s : v.to_f.round(1).to_s
        def roman(i) = Gear::Ascension.roman(i)

        def find_skill(ctx, l, word)
          st = l.defs.find_skill(word) or ctx.fail!("There is no skill called #{word}.")
          st
        end

        def rank_text(l, st, v)
          lv = l.defs.ladder_for(st)&.rank_of(v)
          lv ? "#{roman(lv.index + 1)} - #{lv.name}" : n(v)
        end

        def mark(l, ch, id)
          return "" if l.learned_skill?(ch, id)

          " (temporary)"
        end

        # -- skills -------------------------------------------------------------------

        def skills(ctx)
          l = lib(ctx)
          ch = ctx.actor
          f = fmt(ctx)
          want = ctx.args.empty? ? nil : ctx.args.downcase
          ids = l.skill_ids(ch)
          cats = l.defs.categories
          if want
            cat = cats.values.find { |c| c.id == want || c.name.downcase == want || c.name.downcase.start_with?(want) }
            ctx.fail!("There is no skill category #{ctx.args}.") unless cat || want == "all"
            ids = ids.select { |id| l.defs.skill(id).category == cat.id } if cat
          end
          return ctx.reply("You have no skills#{want ? ' there' : ''} yet. 'skill tree' shows what there is to learn.") if ids.empty?

          # (1.0.11) categories are shown by name: two packs' "Combat" are one heading
          label = ->(cid) { cats[cid]&.name || cid.to_s.capitalize }
          groups = ids.group_by { |id| label.(l.defs.skill(id).category) }
          order = ->(name) { cats.values.select { |c| c.name == name }.map(&:order).min || 0 }
          out = [f.header("Skills")]
          groups.sort_by { |name, _| [order.(name), name] }.each do |name, list|
            rows = list.map do |id|
              st = l.defs.skill(id)
              lv = l.skill_level(ch, id)
              [st.name + mark(l, ch, id), lv["rank"] ? "#{roman(lv['rank_index'])} #{lv['rank']}" : "", n(lv["value"]),
               f.bar(lv["value"], lv["cap"], size: 8)]
            end
            out << f.section(name, f.table(rows, headers: %w[Skill Rank Value Proficiency]))
          end
          out << f.hint("'#{ctx.command.name.sub(/s\z/, '')} <name>' for one skill in full.")
          ctx.reply(f.lines(*out.compact))
        end

        def skill(ctx)
          l = lib(ctx)
          ctx.require_args!
          case ctx.arg(0).downcase
          when "tree" then ctx.reply(tree(ctx, l, ctx.rest(1)))
          when "progress" then ctx.reply(progress(ctx, l))
          when "requirements", "reqs", "requires"
            ctx.require_args!(2)
            ctx.reply(requirements(ctx, l, find_skill(ctx, l, ctx.rest(1))))
          else ctx.reply(card(ctx, l, find_skill(ctx, l, ctx.args)))
          end
        end

        # The skill card (docs/SKILLS.md#presentation).
        def card(ctx, l, st)
          ch = ctx.actor
          f = fmt(ctx)
          cat = l.defs.category(st.category)
          access = l.skill_access?(ch, st.id)
          lv = access ? l.skill_level(ch, st.id) : nil
          head = [["{bold}#{st.name}{x}", cat ? cat.name : ""]]
          head << f.c(:dim, st.description) unless st.description.empty?
          info = []
          if lv
            info << ["Rank", lv["rank"] ? "#{roman(lv['rank_index'])} - #{lv['rank']}" : n(lv["value"])]
            goal = lv["next_at"] || lv["cap"]
            info << ["Progress", "#{n(lv['value'])}/#{n(goal)}"]
            info << ["Proficiency", "#{f.bar(lv['value'], lv['cap'], size: 10)} #{n(lv['percent'])}%"]
            src = l.skill_sources(ch, st.id).map { |s| source_name(ctx, s) }
            info << ["Source", src.join(", ")]
            nat = lv["natural"]
            info << ["Learned", n(nat)] if (nat - lv["value"]).abs > 1e-9 && l.learned_skill?(ch, st.id)
          else
            info << ["Status", "not learned"]
            why = l.skill_problems(ch, st.id)
            info << ["Needs", why.empty? ? "nothing more: find a way to learn it" : why.join(" ")]
          end
          if (p = st.skill["parent"]) && (ps = l.defs.skill(p))
            info << ["Branch of", ps.name]
          end
          techs = l.techniques_for(ch).select { |t, _, _| t.skills.key?(st.id) || t.any_skills.any? { |a| a.key?(st.id) } }
          tech_rows = techs.map do |t, status, why|
            label = { learned: "learned", access: "with equipment", lent: "while lent", available: "available (#{l.mode_words(t.mode)})", locked: "locked" }[status]
            label += ": #{why.join('; ')}" if status == :locked && !why.empty?
            ["#{t.name}#{t.kind == 'technique' ? '' : " (#{t.kind})"}", label]
          end
          specs = (l.defs.skill_children[st.id] || []).map { |cid| l.defs.skill(cid) }.compact
          spec_rows = specs.map { |s| [s.name, l.learned_skill?(ch, s.id) ? "learned" : (l.skill_problems(ch, s.id).empty? ? "open" : "locked")] }
          passive_rows = Array(st.skill["passives"]).map do |pa|
            at = l.skill_at(st, pa["at"] || 0)
            reached = lv && lv["value"] + 1e-9 >= at
            what = (Array(pa["mods"]).map { |m| "#{m['stat'] || m['resource']} #{m['op'] == 'percent' ? "#{n(m['value'])}%" : "+#{n(m['value'])}"}" } +
                    Array(pa["effects"]).map { |x| x["name"] || x["id"] || x.to_s }).join(", ")
            ["#{pa['name'] || what}", reached ? "active" : "at #{pa['at']}"]
          end
          ctx.reply(f.card(head, [[nil, info], ["Techniques", tech_rows], ["Specializations", spec_rows], ["Passive effects", passive_rows]]))
        end

        def source_name(ctx, src)
          src == "permanent" ? "Learned" : Presentation::Sources.label(ctx.engine, src, entity: ctx.actor)
        end

        def tree(ctx, l, word)
          ch = ctx.actor
          f = fmt(ctx)
          kids = l.defs.skill_children
          roots = if word.to_s.strip.empty?
                    l.defs.skills.values.reject { |s| s.skill["parent"] && l.defs.skill(s.skill["parent"]) }
                  else
                    [find_skill(ctx, l, word)]
                  end
          lines = [f.header("Skill tree")]
          walk = lambda do |st, depth|
            v = l.skill_value(ch, st.id)
            state = if v then "#{rank_text(l, st, v)}#{mark(l, ch, st.id)}"
                    elsif l.skill_problems(ch, st.id).empty? then "open to learn"
                    else "locked"
                    end
            tag = st.skill["specialization"] ? " [specialization]" : ""
            lines << "#{'  ' * depth}#{depth.zero? ? '' : (f.style.unicode ? '└ ' : '- ')}#{st.name}#{tag} - #{state}"
            (kids[st.id] || []).each { |c| (s = l.defs.skill(c)) && walk.(s, depth + 1) }
          end
          roots.group_by { |st| l.defs.category(st.category)&.name || st.category.to_s }.each do |name, list|
            lines << f.subheader(name) if word.to_s.strip.empty?
            list.each { |st| walk.(st, 0) }
          end
          f.lines(*lines)
        end

        def progress(ctx, l)
          ch = ctx.actor
          f = fmt(ctx)
          ids = l.skill_ids(ch)
          return "You have no skills yet." if ids.empty?

          rows = ids.map do |id|
            st = l.defs.skill(id)
            lv = l.skill_level(ch, id)
            nxt = lv["next_at"]
            [st.name, lv["rank"].to_s, nxt ? "#{n(lv['natural'])}/#{n(nxt)}" : "top rank", nxt ? f.progress(lv["natural"], nxt, size: 8) : ""]
          end
          f.lines(f.header("Skill progress"), f.table(rows, headers: ["Skill", "Rank", "Progress", ""]))
        end

        def requirements(ctx, l, st)
          ch = ctx.actor
          f = fmt(ctx)
          h = st.skill
          rows = []
          (h["prereqs"] || {}).each do |sid, min|
            have = l.skill_value(ch, sid, :natural)
            rows << [f.status(have && have >= min, "#{l.defs.skill(sid)&.name || sid} #{n(min)}"), have ? n(have) : "none"]
          end
          (h["stats"] || {}).each do |sid, min|
            have = l.value(ch, sid).to_f
            rows << [f.status(have >= min.to_f, "#{l.defs.stat(sid)&.name || sid} #{n(min)}"), n(have)]
          end
          if h["requires"]
            ok, why = Gear::Conditions.check(ctx.engine, ch, h["requires"])
            rows << [f.status(ok, ok ? "other requirements" : why.to_s), ""]
          end
          methods = Array(h["methods"] || l.skill_policy("methods")) - %w[script admin]
          out = [f.header("#{st.name}: requirements")]
          out << (rows.empty? ? "  Nothing to meet first." : f.table(rows.map { |a, b| [a, b] }, headers: %w[Requirement You]))
          out << "  Learned through: #{methods.join(', ')}."
          trainers = l.defs.trainers.values.select { |t| t.skills.key?(st.id) }
          out << "  Taught by: #{trainers.map(&:name).join(', ')}." unless trainers.empty?
          out << "  #{f.c(:good, 'You have learned it.')}" if l.learned_skill?(ch, st.id)
          f.lines(*out)
        end

        # -- techniques -----------------------------------------------------------------

        def plural(word) = word.to_s.match?(/[^aeiou]y\z/) ? "#{word.to_s[0..-2]}ies" : "#{word}s"

        def aliases(ctx)
          sc = ctx.engine.respond_to?(:shortcuts) ? ctx.engine.shortcuts : nil
          ctx.fail!("There are no technique shortcuts here.") unless sc&.enabled? && ctx.actor.is_a?(Character)
          ctx.reply(Shortcuts.all_list(sc, ctx.actor))
        end

        def techniques(ctx, kind)
          l = lib(ctx)
          ch = ctx.actor
          f = fmt(ctx)
          all = ctx.arg(0)&.casecmp?("all")
          list = l.techniques_for(ch, kind: kind)
          word = kind ? plural(kind) : "techniques" # (1.0.11: "abilities", not "abilitys")
          return ctx.reply("This game has no #{word}.") if list.empty?

          groups = { learned: [], access: [], lent: [], available: [], locked: [] }
          list.each { |t, status, why| groups[status] << [t, why] }
          line = ->(t, extra) { "#{t.name}#{kind || t.kind == 'technique' ? '' : " (#{t.kind})"}#{extra}" }
          out = [f.header(word.capitalize)]
          out << f.section("Learned", f.list(groups[:learned].map { |t, why| line.(t, why.empty? ? '' : " - needs #{why.join('; ')} now") }))
          out << f.section("With your equipment", f.list(groups[:access].map { |t, _| line.(t, '') }))
          out << f.section("While your lent skill lasts", f.list(groups[:lent].map { |t, why| line.(t, " - to learn it: #{why.join('; ')} of your own") }))
          out << f.section("Available", f.list(groups[:available].map { |t, _| line.(t, " - #{l.mode_words(t.mode)}") }))
          if all
            out << f.section("Locked", f.list(groups[:locked].map { |t, why| line.(t, " - needs #{why.join('; ')}") }))
          elsif !groups[:locked].empty?
            out << f.hint("#{groups[:locked].size} more locked: '#{ctx.command.name} all'.")
          end
          out << "  You know no #{word} yet." if groups.values_at(:learned, :access, :lent, :available).all?(&:empty?) && !all
          ctx.reply(f.lines(*out.compact))
        end

        # -- training ------------------------------------------------------------------

        def train(ctx)
          l = lib(ctx)
          ch = ctx.actor
          here = l.trainers_here(ch)
          ctx.fail!("There is no one here to train you.") if here.empty?
          return ctx.reply(offers(ctx, l, here)) if ctx.args.empty?

          r = guarded(ctx) { l.train(ch, ctx.args) }
          ctx.reply("#{l.defs.skill(r['skill']).name} is now #{n(l.skill_value(ch, r['skill']) || 0)}.") if r["skill"]
        end

        def offers(ctx, l, here)
          ch = ctx.actor
          f = fmt(ctx)
          out = []
          here.each do |t, npc|
            rows = t.skills.map do |sid, spec|
              st = l.defs.skill(sid) or next
              q = l.training_quote(ch, sid, t, spec)
              why = l.training_problems(ch, sid, t, spec, npc)
              cost = (q["fee"].map { |c, a| (ctx.engine.economy.currency(c)&.format(a) || "#{a} #{c}") } + q["materials"].map { |m| "#{m['qty'] || 1} #{m['item'] || m['tag']}" }).join(", ")
              [st.name, "up to #{n(q['max'])}", cost.empty? ? "free" : cost, why.empty? ? (q["learn"] ? "learn" : "+#{n(q['xp'])}") : why.first]
            end.compact
            t.techniques.each do |tid|
              tech = l.defs.technique(tid) or next
              status, why = l.technique_status(ch, tid)
              rows << [tech.name, tech.kind, "", { learned: "known", locked: "needs #{why.join('; ')}", lent: "needs #{why.join('; ')} of your own" }[status] || "learn"]
            end
            out << f.section("#{npc.name.capitalize} (#{t.name})", f.table(rows, headers: ["Teaches", "", "Cost", ""]))
          end
          f.lines(*out.compact, f.hint("'train <skill or technique>' to train."))
        end

        def learn(ctx)
          l = lib(ctx)
          ctx.require_args!
          ch = ctx.actor
          item = Targeting.find(ch.items, ctx.args)
          g = ctx.engine.gear
          if item && g.enabled? && g.gear?(item) && g.view(item).gear_data["teaches_skill"]
            r = guarded(ctx) { l.use_skill_item(ch, item) }
            ctx.reply("You study #{item.name}#{r['xp'].to_f.positive? ? " (+#{n(r['xp'])})" : ''}.")
            return
          end
          tech = l.defs.find_technique(ctx.args)
          if tech
            if l.trainer_for(ch, tech.id)
              guarded(ctx) { l.train(ch, tech.id) }
              return
            end

            status, why = l.technique_status(ch, tech.id)
            ctx.fail!("You already know #{tech.name}.") if status == :learned
            ctx.fail!("You can't learn #{tech.name} yet: #{why.join('; ')}.") if status == :locked
            ctx.fail!("#{tech.name} needs no learning: it comes with your equipment.") if status == :access
            ctx.fail!("You can use #{tech.name} only while your lent skill lasts: #{why.join('; ')} of your own to learn it.") if status == :lent
            ctx.fail!("#{tech.name} is learned #{l.mode_words(tech.mode)}.") unless tech.mode == "auto"
            guarded(ctx) { l.learn_technique(ch, tech.id, via: "auto") }
            return
          end
          st = l.defs.find_skill(ctx.args)
          if st && l.trainer_for(ch, st.id)
            guarded(ctx) { l.train(ch, st.id) }
            return
          end
          ctx.fail!(st ? "No one here teaches #{st.name}: 'skill requirements #{st.id}' shows how it is learned." : "There is no #{ctx.args} to learn.")
        end

        def practice(ctx)
          l = lib(ctx)
          ctx.require_args!
          st = find_skill(ctx, l, ctx.args)
          gained = guarded(ctx) { l.practice(ctx.actor, st.id) }
          ctx.reply(gained.positive? ? "You practise #{st.name} (+#{n(gained)})." : "You practise #{st.name}, but learn nothing new just now.")
        end

        def masteries(ctx)
          l = lib(ctx)
          ch = ctx.actor
          f = fmt(ctx)
          learned = l.skill_ids_learned(ch).filter_map { |id| l.defs.skill(id) }
          mastered = learned.select { |st| l.skill_mastered?(ch, st.id) }
          specs = learned.select { |st| st.skill["specialization"] }
          out = [f.header("Masteries")]
          out << f.section("Mastered", f.list(mastered.map { |st| "#{st.name} (#{n(l.skill_value(ch, st.id, :natural))})" }))
          out << f.section("Specializations", f.list(specs.map { |st| "#{st.name}#{(p = l.defs.skill(st.skill['parent'])) ? " (#{p.name})" : ''}" }))
          out << "  None yet." if mastered.empty? && specs.empty?
          ctx.reply(f.lines(*out.compact))
        end

        def teach(ctx)
          l = lib(ctx)
          ctx.require_args!(2)
          student = ctx.room&.characters&.find { |c| !c.equal?(ctx.actor) && Targeting.find([c], ctx.arg(0)) }
          ctx.fail!("There is no #{ctx.arg(0)} here to teach.") unless student
          st = find_skill(ctx, l, ctx.rest(1))
          gained = guarded(ctx) { l.teach(ctx.actor, student, st.id) }
          ctx.reply("You teach #{student.name} #{st.name} (+#{n(gained)}).")
          student.send_text("#{ctx.actor.name} teaches you #{st.name} (+#{n(gained)}).")
        end
      end
    end
  end
end
