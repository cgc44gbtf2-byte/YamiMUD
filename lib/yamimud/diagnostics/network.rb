# frozen_string_literal: true

module YamiMUD
  module Diagnostics
    # What can be told about connections without telling what goes over them:
    # options, client, sizes, buffers, what went wrong. Never a line typed,
    # a message sent or a word of a password; the address only to admins who
    # could see it in `users` anyway.
    module Network
      SLOW_SECONDS = 5      # taking nothing for so long while something waits
      SLOW_BYTES = 65_536   # or so much waiting

      def connections
        @engine.sessions.values.filter_map { |s| s.connection.respond_to?(:traffic) ? s : nil }
      end

      def connection_state(s)
        c = s.connection
        return "closed" if c.closed?
        return "handshaking" if c.handshaking? || !c.ready?

        slow?(s) ? "slow" : "open"
      end

      def slow?(s)
        t = s.connection.traffic
        t["stuck_for"] >= SLOW_SECONDS || t["waiting"] >= SLOW_BYTES
      end

      def connection_report(s)
        c = s.connection
        pr = s.protocols
        info = pr&.info || {}
        telnet = c.telnet
        { "id" => s.id, "who" => s.character&.name || s.account&.name, "doing" => s.state_name, "state" => connection_state(s),
          "since" => (Time.now - c.connected_at).round, "idle" => (Time.now - c.last_input_at).round,
          "transport" => info[:transport], "tls" => c.tls?, "client" => info[:client], "terminal" => info[:terminal], "mtts" => info[:mtts],
          "size" => info[:size], "columns" => pr.respond_to?(:width) ? pr.width : nil, "charset" => info[:charset], "color" => info[:color],
          "options" => (info[:options] || {}).transform_keys(&:to_s), "unanswered" => telnet.unanswered.transform_keys(&:to_s),
          "gmcp" => pr&.gmcp? || false, "gmcp_packages" => pr ? pr.gmcp_supports.size : 0, "msdp" => info[:msdp], "mxp" => info[:mxp], "mccp" => info[:mccp],
          "web_client" => !s.web_ui.nil?, "traffic" => c.traffic, "trouble" => telnet.trouble.dup }
      end

      def network_summary
        list = connections
        t = list.map { |s| s.connection.traffic }
        sum = ->(k) { t.sum { |x| x[k] } }
        { "connections" => list.size, "playing" => list.count(&:character), "web" => list.count(&:web_ui), "gmcp" => list.count { |s| s.protocols&.gmcp? },
          "input_waiting" => sum.("input_waiting"), "lines_waiting" => sum.("lines_waiting"), "output_waiting" => sum.("waiting"), "output_held" => sum.("held"),
          "most_waiting" => t.map { |x| x["most_waiting"] }.max.to_i, "dropped_lines" => sum.("dropped_lines"),
          "slow" => list.select { |s| slow?(s) }.map(&:id), "trouble" => list.sum { |s| s.connection.telnet.trouble.values.sum } }
      end
    end
  end
end
