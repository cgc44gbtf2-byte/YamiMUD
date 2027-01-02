# frozen_string_literal: true

module YamiMUD
  module Triggers
    # Watching triggers at work (`trigger trace`): off unless a member of
    # staff turns it on, for one thing, one person, one place or one event,
    # for a few minutes, into a short list that forgets its oldest lines.
    # While nobody watches, the whole of it is one test of a flag.
    module Tracing
      MAX_LINES = 200
      MAX_WATCHES = 8
      DEFAULT_MINUTES = 10
      MAX_MINUTES = 60

      Watch = Struct.new(:who, :account, :session, :what, :until, :lines, :dropped, :live, keyword_init: true)

      def init_tracing
        @watches = []
      end

      def tracing? = !@watches.empty?
      def watches = @watches.dup

      # what: {"trigger" => id} {"keys" => ["room:..."]} {"actor" => id} {"event" => "after_enter"} {} (everything)
      def watch!(ctx_account, session, what, minutes: DEFAULT_MINUTES, live: true)
        prune_watches
        unwatch!(ctx_account)
        raise ValidationError, "#{MAX_WATCHES} people are watching already" if @watches.size >= MAX_WATCHES

        w = Watch.new(account: ctx_account, session: session, what: what, live: live, lines: [], dropped: 0,
                      until: now + (minutes.to_f.clamp(1, MAX_MINUTES) * 60))
        @watches << w
        @engine.scheduler.after(w.until - now, owner: w, name: "trigger trace") { prune_watches }
        w
      end

      def unwatch!(account)
        gone, @watches = @watches.partition { |w| w.account == account }
        gone.each { |w| @engine.scheduler.cancel_owner(w) }
        gone.first
      end

      def watch_of(account) = prune_watches && @watches.find { |w| w.account == account }

      def prune_watches
        t = now
        @watches.reject! { |w| w.until <= t || (w.session && w.session.closed?) }
        @watches
      end

      # -- what is written down ------------------------------------------------------------------------------

      def trace_event(spec, h, list)
        line = nil
        each_watch(h, nil, spec.id) do |w|
          next if list.any? && !w.what.empty? && !w.what.key?("event")

          line ||= "#{spec.id} #{place_words(h)}#{actor_words(h)}: #{list.empty? ? 'no trigger' : "#{list.size} trigger#{'s' if list.size > 1}"}"
          put_line(w, line) unless list.empty? && w.what.empty?
        end
      end

      def trace_run(t, h, result, note, ms = nil)
        words = { done: "{green}ran{x}", refused: "{yellow}refused{x}", skipped: "{dim}skipped{x}", failed: "{red}error{x}" }[result]
        line = nil
        each_watch(h, t, t.on) do |w|
          line ||= "#{t.id} (#{t.on}) #{place_words(h)}#{actor_words(h)}: #{words}#{" {dim}#{ANSI.escape(note.to_s[0, 200])}{x}" if note}#{" #{ms.round(2)} ms" if ms}"
          put_line(w, line)
        end
      end

      def trace_timer(t, entry, result, note, room, ms = nil)
        return unless tracing?

        h = Events::Happening.new(room: room, keys: [t.target || entry["owner"]], facts: {})
        trace_run(Trigger.new(id: "timer #{t.id}", on: "expire", target: t.target), h, result, note, ms)
      end

      def trace_note(text)
        @watches.each { |w| put_line(w, text) }
      end

      def each_watch(h, trigger, event)
        @watches.each do |w|
          next if w.until <= now

          what = w.what
          next if what["trigger"] && (trigger.nil? || trigger.id.delete_prefix("timer ") != what["trigger"])
          next if what["event"] && what["event"] != event
          next if what["actor"] && h.actor&.id != what["actor"]
          next if what["areas"] && !(h.room ? what["areas"].include?(h.room.area&.key) : (trigger && what["areas"].include?(trigger.where)))
          next if what["keys"] && (what["keys"] & (h.keys + [(Events.room_key(h.room) if h.room), trigger&.target])).empty?

          yield w
        end
      end

      # Names and places only: what somebody said, typed or wrote never
      # comes here, and nothing of an account does.
      def actor_words(h) = h.actor.respond_to?(:name) ? " by #{h.actor.name}" : ""
      def place_words(h) = h.room ? "at #{h.room.id}" : "on #{Array(h.keys).first}"

      def put_line(w, text)
        return w.until = 0 if w.session&.closed? # (they have gone: nobody reads it, and it ends)

        w.lines << [now, text]
        if w.lines.size > MAX_LINES
          w.lines.shift
          w.dropped += 1
        end
        w.session&.send_line("{dim}[trigger]{x} #{text}") if w.live
      end
    end
  end
end
