# frozen_string_literal: true

module YamiMUD
  module Protocols
    # MSSP (Mud Server Status Protocol, telnet option 70) used by MUD
    # directories and crawlers (MudVault, TMC, Grapevine, the TinTin++ crawler)
    # to read live game status. Also supports the plain-text variant: a client
    # sending the line "MSSP-REQUEST" gets an MSSP-REPLY block.
    module MSSP
      VAR = 1
      VAL = 2
      STRIP = /[\x00-\x1F\xFF]/n

      module_function

      def telnet_payload(vars)
        out = String.new(encoding: Encoding::BINARY)
        vars.each do |name, value|
          values = Array(value)
          next if values.empty?

          out << VAR.chr << clean(name)
          values.each { |v| out << VAL.chr << clean(v) }
        end
        out
      end

      def text_reply(vars)
        lines = ["MSSP-REPLY-START"]
        vars.each do |name, value|
          values = Array(value)
          next if values.empty?

          lines << ([text_clean(name)] + values.map { |v| text_clean(v) }).join("\t")
        end
        lines << "MSSP-REPLY-END"
        "\n#{lines.join("\n")}\n"
      end

      def clean(value) = value.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?").b.gsub(STRIP, "")
      def text_clean(value) = value.to_s.gsub(/[\x00-\x1F\x7F]/, " ")
    end
  end
end
