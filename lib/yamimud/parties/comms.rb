# frozen_string_literal: true

module YamiMUD
  module Parties
    # Party chat, announcements, the party's history, ready checks and
    # marks (mixed into Parties::System).
    #
    # Who hears party chat is decided for each listener: the policy's range
    # (anywhere, the same universe, area or room), never across instances
    # unless allowed, not with a blocking flag (the speaker's "silenced",
    # the listener's deaf_flags), and pack rules (party_comm_rule). Text is
    # the speaker's words only: colour and link codes are escaped, so a
    # message can't imitate the party's or the system's own lines.
    module Comms
      MAX_TEXT = 400

      def clean_text(text)
        t = text.to_s.gsub(ANSI::CONTROL, " ").gsub(/[\r\n\t]/, " ").squeeze(" ").strip[0, MAX_TEXT]
        raise ValidationError, "Say what?" if t.empty?

        ANSI.escape(t)
      end

      # -- restrictions --------------------------------------------------------------------------

      def universe_of(room) = room&.area&.props&.[]("universe")

      # The instance a room belongs to (an area's "instance" prop; a future
      # instance system sets it). nil: the shared world.
      def instance_of(room) = room&.area&.props&.[]("instance")

      def comm = policy("comm") || {}

      # Why `speaker` can't speak to the party at all (nil: they can).
      def speak_restriction(speaker)
        flag = Array(comm["block_flags"]).find { |f| speaker.respond_to?(:flag?) && speaker.flag?(f.to_s) }
        return "You can't speak to your party now." if flag

        comm_rules.each do |id, hook|
          v = guarded("party comm rule #{id}") { hook.call(speaker, nil, :speak, @engine.api) }
          return v if v.is_a?(String)
        end
        nil
      end

      # Why `listener` can't hear `speaker` (nil: they can).
      def hear_restriction(speaker, listener, kind = :chat)
        return nil if speaker.equal?(listener)

        a = speaker.room
        b = listener.room
        return "nowhere" unless a && b

        case comm["range"].to_s
        when "room" then return "out of range" unless a.equal?(b)
        when "area" then return "out of range" unless a.area.equal?(b.area)
        when "universe" then return "another plane" unless universe_of(a) == universe_of(b)
        end
        return "another instance" if comm["instances"].to_s != "any" && instance_of(a) != instance_of(b)
        return "can't hear" if Array(comm["deaf_flags"]).any? { |f| listener.respond_to?(:flag?) && listener.flag?(f.to_s) }

        comm_rules.each do |id, hook|
          v = guarded("party comm rule #{id}") { hook.call(speaker, listener, kind, @engine.api) }
          return v if v.is_a?(String)
        end
        nil
      end

      # The rules named in comm.rules, or every party_comm_rule when none is named.
      def comm_rules
        hooks = @defs.hooks[:comm_rules]
        names = Array(comm["rules"]).map(&:to_s)
        names.empty? ? hooks : hooks.slice(*names)
      end

      # -- chat and announcements ----------------------------------------------------------------

      def chat(speaker, text, kind: "chat")
        p = require_party!(speaker)
        msg = clean_text(text)
        if (why = speak_restriction(speaker))
          raise ValidationError, why
        end
        if kind == "announce"
          require!(p, speaker, "announce")
        end
        ev = @engine.events.publish(:party_message, party: p, actor: speaker, message: msg, kind: kind)
        raise ValidationError, ev.cancel_reason || "Your message doesn't reach the party." if ev.cancelled?

        heard = 0
        to = [speaker.id]
        online_chars(p).each do |c|
          next if !c.equal?(speaker) && hear_restriction(speaker, c, kind.to_sym)

          line = if kind == "announce"
                   "{byellow}[Party] #{speaker.name} announces: #{msg}{x}"
                 else
                   "{green}[Party] #{c.equal?(speaker) ? 'You' : speaker.name}: #{msg}{x}"
                 end
          c.tagged({ "c" => "chat", "ch" => "party" }) { tell(c, line) }
          @engine.gmcp_channel_text(c, "party", speaker.name, ANSI.strip(line)) if @engine.respond_to?(:gmcp_channel_text)
          next if c.equal?(speaker)

          heard += 1
          to << c.id
        end
        record(p, kind, speaker.name, ANSI.strip(msg), to: to)
        @stats[:messages] += 1
        tell(speaker, "{bblack}(No one in your party can hear you.){x}") if heard.zero? && p.size > 1
        heard
      end

      def announce(speaker, text) = chat(speaker, text, kind: "announce")

      # What a member may read of the party's history: only what reached
      # them. Messages carry who heard them (range, planes, instances,
      # deafness, rules, being online were applied as they were said);
      # nothing from before they joined (this time); notices every member
      # was told. (A message saved before recipients were recorded is shown
      # to its speaker only.)
      def history_for(char, count = 20)
        p = require_party!(char)
        m = p.member(char.id)
        prune_history(p)
        p.history.select { |h| history_visible?(h, char, m) }.last(count.to_i.clamp(1, 200))
      end

      def history_visible?(h, char, m)
        return false unless h["n"] ? h["n"].to_i > m.seen.to_i : h["t"].to_f >= m.joined
        return Array(h["to"]).include?(char.id) if h.key?("to")
        return h["from"] == char.name if %w[chat announce].include?(h["kind"])

        true
      end

      # -- ready checks --------------------------------------------------------------------------

      def ready_check(actor, label = nil, kind: "ready", data: nil)
        p = require_party!(actor)
        require!(p, actor, "ready")
        raise ValidationError, "A ready check is already running." if p.check

        lbl = label.to_s.strip.empty? ? nil : clean_text(label)
        p.check = { "id" => ID.generate("rc"), "label" => lbl, "by" => actor.id, "kind" => kind, "at" => now,
                    "until" => now + policy("ready_seconds").to_f, "answers" => { actor.id => true }, "data" => data }.compact
        p.members.each_value { |m| m.ready = nil }
        p.member(actor.id).ready = true
        notify(p, "{yellow}#{actor.name} calls a ready check#{": #{lbl}" if lbl}. '#{cmd('ready')} yes' or '#{cmd('ready')} no'.{x}", except: actor)
        tell(actor, "You call a ready check.")
        publish(:party_ready_check_started, party: p, by: actor, check: p.check)
        dirty!(p)
        finish_ready_check(p) if all_answered?(p)
        p.check
      end

      def answer_ready(char, yes)
        p = require_party!(char)
        raise ValidationError, "There is no ready check running." unless p.check

        p.check["answers"][char.id] = yes ? true : false
        p.member(char.id).ready = yes ? true : false
        notify(p, "#{char.name} is #{yes ? '{green}ready{x}' : '{red}not ready{x}'}.", record: false)
        publish(:party_ready_check_answered, party: p, character: char, ready: yes ? true : false)
        dirty!(p)
        finish_ready_check(p) if all_answered?(p)
        yes
      end

      def all_answered?(p) = p.online.all? { |m| p.check["answers"].key?(m.id) }

      def finish_ready_check(p)
        c = p.check or return
        p.check = nil
        ans = c["answers"]
        ready = p.members.values.select { |m| ans[m.id] == true }
        not_ready = p.members.values.select { |m| ans[m.id] == false }
        silent = p.members.values.reject { |m| ans.key?(m.id) }
        silent.each { |m| m.ready = false }
        all = not_ready.empty? && silent.empty?
        result = { "id" => c["id"], "kind" => c["kind"], "label" => c["label"], "all_ready" => all, "at" => now.round(1),
                   "ready" => ready.map(&:id), "not_ready" => not_ready.map(&:id), "no_answer" => silent.map(&:id), "data" => c["data"] }.compact
        p.props["last_check"] = result
        words = all ? "{green}Everyone is ready.{x}" : "Ready: #{ready.map(&:name).join(', ').then { |s| s.empty? ? 'nobody' : s }}" \
                                                       "#{"; not ready: #{not_ready.map(&:name).join(', ')}" unless not_ready.empty?}" \
                                                       "#{"; no answer: #{silent.map(&:name).join(', ')}" unless silent.empty?}."
        notify(p, "Ready check#{" (#{c['label']})" if c['label']}: #{words}")
        publish(:party_ready_check_completed, party: p, result: result)
        dirty!(p)
        result
      end

      # -- marks ---------------------------------------------------------------------------------

      # A target for everyone: someone the marker can see (members in
      # another instance are told only that there is one).
      def mark_target(actor, target)
        p = require_party!(actor)
        require!(p, actor, "mark")
        raise ValidationError, "Mark whom?" unless target && target.world && target.room
        raise ValidationError, "You can't mark a member of your party." if same_party?(actor, target)

        p.marks["target"] = { "id" => target.id, "name" => target.respond_to?(:pn) ? target.pn : target.name, "room" => target.room.id,
                              "by" => actor.name, "at" => now.round(1), "until" => (now + policy("mark_seconds").to_f).round(1) }
        each_hearing(p, actor) { |c| tell(c, "{yellow}[Party] #{actor.name} marks #{p.marks['target']['name']} as the target.{x}") }
        publish(:party_marked, party: p, by: actor, kind: "target", mark: p.marks["target"])
        dirty!(p)
        p.marks["target"]
      end

      def mark_location(actor, label = nil, kind: "location")
        p = require_party!(actor)
        require!(p, actor, kind == "gather" ? "gather" : "mark")
        room = actor.room or raise ValidationError, "You are nowhere."
        lbl = label.to_s.strip.empty? ? nil : clean_text(label)
        p.marks["location"] = { "room" => room.id, "name" => room.name, "area" => room.area&.name, "label" => lbl, "kind" => kind,
                                "by" => actor.name, "at" => now.round(1), "until" => (now + policy("mark_seconds").to_f).round(1) }.compact
        each_hearing(p, actor) do |c|
          where = location_words(c, room)
          tell(c, kind == "gather" ? "{yellow}[Party] #{actor.name} calls the party to gather at #{where}.{x}" :
                                     "{yellow}[Party] #{actor.name} marks #{where}#{" (#{lbl})" if lbl}.{x}")
        end
        publish(kind == "gather" ? :party_gathered : :party_marked, party: p, by: actor, kind: kind, mark: p.marks["location"])
        dirty!(p)
        p.marks["location"]
      end

      def clear_marks(actor)
        p = require_party!(actor)
        require!(p, actor, "mark")
        p.marks.clear
        notify(p, "#{actor.name} clears the party's marks.")
        dirty!(p)
      end

      # Every online member who can hear `actor` (and the actor).
      def each_hearing(p, actor)
        online_chars(p).each { |c| yield c if c.equal?(actor) || hear_restriction(actor, c, :notice).nil? }
      end

      # A place, as far as `viewer` may know it: within their instance, the
      # room and area; outside it, nothing more than "elsewhere".
      def location_words(viewer, room)
        return "somewhere" unless room
        return "a place in another instance" if instance_of(viewer.room) != instance_of(room)

        here = viewer.room.equal?(room) ? " (here)" : ""
        "#{room.name}#{", #{room.area.name}" if room.area && !viewer.room&.area.equal?(room.area)}#{here}"
      end

      # The marks as `viewer` may see them.
      def marks_for(p, viewer)
        p.marks.to_h do |k, mk|
          room = world&.room(mk["room"])
          same = room && instance_of(viewer.room) == instance_of(room)
          [k, same ? mk.except("until") : { "kind" => mk["kind"] || k, "by" => mk["by"], "elsewhere" => true }]
        end
      end
    end
  end
end
