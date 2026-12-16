# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Configurable global player announcements for live updates, countdowns,
    # cancellations, maintenance notices, and completion messages.
    class Notifications
      DEFAULTS = {
        "available" => "[SYSTEM] A YamiMUD update is available (%{version}).",
        "scheduled" => "[SYSTEM] Server update scheduled in %{remaining}.",
        "countdown" => "[SYSTEM] Server update in %{remaining}.",
        "cancelled" => "[SYSTEM] Scheduled server update has been cancelled.",
        "saving" => "[SYSTEM] Saving world and character data...",
        "applying" => "[SYSTEM] Performing live server update...",
        "complete" => "[SYSTEM] Update successful. Welcome to YamiMUD v%{version}.",
        "maintenance" => "[SYSTEM] Maintenance deployment in progress: %{reason}",
        "reconnect_required" => "[SYSTEM] Notice: encrypted connections without TLS front will need to reconnect shortly.",
        "rollback" => "[SYSTEM] Server rolled back to release %{release}."
      }.freeze

      COUNTDOWN_MARKS = [300, 120, 60, 30, 10, 5, 3, 2, 1].freeze

      def initialize(engine)
        @engine = engine
      end

      def announce(key, **vars)
        msg = format_message(key, **vars)
        return if msg.nil? || msg.empty?

        @engine.announce("{byellow}#{msg}{x}")
        msg
      end

      def format_message(key, **vars)
        custom = @engine.config["deployment.messages"]
        template = (custom.is_a?(Hash) && custom[key.to_s]) || DEFAULTS[key.to_s]
        return nil unless template

        rendered = template.dup
        vars.each { |k, v| rendered.gsub!("%{#{k}}", v.to_s) }
        rendered
      end

      def human_duration(seconds)
        s = seconds.to_i
        if s >= 60 && (s % 60).zero?
          mins = s / 60
          "#{mins} #{mins == 1 ? 'minute' : 'minutes'}"
        elsif s >= 60
          "#{s / 60}m #{s % 60}s"
        else
          "#{s} #{s == 1 ? 'second' : 'seconds'}"
        end
      end
    end
  end
end
