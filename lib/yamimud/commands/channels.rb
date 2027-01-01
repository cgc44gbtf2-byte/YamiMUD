# frozen_string_literal: true

module YamiMUD
  module Commands
    # Global communication channels. Each channel gets a command of the same
    # name; players can mute channels with `channels <name> off`.
    class Channels
      Channel = Struct.new(:name, :capability, :color, :description, :owner, keyword_init: true)

      def initialize(engine)
        @engine = engine
        @channels = {}
      end

      def register(name, capability: "play", color: "cyan", description: nil, owner: :core)
        name = name.to_s.downcase
        raise ContentError, "channel '#{name}' already exists" if @channels.key?(name) && @channels[name].owner != owner

        ch = Channel.new(name: name, capability: capability, color: color,
                         description: description || "The #{name} channel.", owner: owner)
        @channels[name] = ch
        @engine.commands.register(name, capability: capability, category: "communication", owner: owner,
                                        usage: "#{name} <message>", help: ch.description) do |ctx|
          ctx.require_args!
          @engine.channels.broadcast(ch, ctx.actor, ctx.args)
        end
        ch
      end

      def unregister_owner(owner) = @channels.delete_if { |_, c| c.owner == owner }

      def [](name) = @channels[name.to_s.downcase]
      def all = @channels.values.sort_by(&:name)

      def muted?(char, channel) = Array(char.setting("muted_channels", [])).include?(channel.name)

      def can_hear?(char, channel)
        account = char.session&.account
        account && Permissions.allowed?(account.role, channel.capability) && !muted?(char, channel)
      end

      def broadcast(channel, speaker, message)
        if speaker.is_a?(Character) && muted?(speaker, channel)
          speaker.send_text("You have the #{channel.name} channel muted.")
          return
        end
        ev = @engine.events.publish(:channel_message, channel: channel.name, actor: speaker, message: message)
        return if ev.cancelled?

        line = "{#{channel.color}}[#{channel.name.capitalize}] #{speaker.name}: #{message}{x}"
        @engine.world.players.each do |c|
          next unless can_hear?(c, channel)

          c.tagged({ "c" => "chat", "ch" => channel.name, "staff" => channel.capability.to_s == "play" ? nil : true }.compact) { c.send_text(line) }
          @engine.gmcp_channel_text(c, channel.name, speaker.name, line)
        end
      end
    end
  end
end
