# frozen_string_literal: true

module YamiMUD
  module Protocols
    # MSDP (Mud Server Data Protocol, telnet option 69) wire codec.
    #
    #   MSDP_VAR 1, MSDP_VAL 2, TABLE_OPEN 3, TABLE_CLOSE 4,
    #   ARRAY_OPEN 5, ARRAY_CLOSE 6
    module MSDP
      VAR = 1
      VAL = 2
      TABLE_OPEN = 3
      TABLE_CLOSE = 4
      ARRAY_OPEN = 5
      ARRAY_CLOSE = 6
      STRIP = /[\x00-\x06\xFF]/n
      MAX_DEPTH = 8

      module_function

      def encode(pairs)
        out = String.new(encoding: Encoding::BINARY)
        pairs.each { |name, value| out << encode_pair(name, value) }
        out
      end

      def encode_pair(name, value)
        VAR.chr + clean(name) + VAL.chr + encode_value(value)
      end

      def encode_value(value, depth = 0)
        return "".b if depth > MAX_DEPTH

        case value
        when Hash
          TABLE_OPEN.chr + value.map { |k, v| VAR.chr + clean(k) + VAL.chr + encode_value(v, depth + 1) }.join.b + TABLE_CLOSE.chr
        when Array
          ARRAY_OPEN.chr + value.map { |v| VAL.chr + encode_value(v, depth + 1) }.join.b + ARRAY_CLOSE.chr
        when true then "1".b
        when false then "0".b
        when nil then "".b
        else clean(value)
        end
      end

      def clean(value) = value.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?").b.gsub(STRIP, "")

      # Returns [[name, value], ...]. Repeated VALs for one VAR become an array.
      def decode(data)
        bytes = data.b.bytes
        pos = 0
        pairs = []
        while pos < bytes.size
          pos += 1 until pos >= bytes.size || bytes[pos] == VAR
          break if pos >= bytes.size

          name, pos = read_string(bytes, pos + 1)
          values = []
          while pos < bytes.size && bytes[pos] == VAL
            value, pos = read_value(bytes, pos + 1, 0)
            values << value
          end
          pairs << [name, values.size == 1 ? values.first : values]
        end
        pairs
      end

      def read_string(bytes, pos)
        start = pos
        pos += 1 while pos < bytes.size && bytes[pos] > ARRAY_CLOSE
        [bytes[start...pos].pack("C*").force_encoding(Encoding::UTF_8).scrub("?"), pos]
      end

      def read_value(bytes, pos, depth)
        return ["", pos] if depth > MAX_DEPTH

        case bytes[pos]
        when TABLE_OPEN
          table = {}
          pos += 1
          while pos < bytes.size && bytes[pos] != TABLE_CLOSE
            if bytes[pos] == VAR
              key, pos = read_string(bytes, pos + 1)
              if bytes[pos] == VAL
                v, pos = read_value(bytes, pos + 1, depth + 1)
                table[key] = v
              end
            else
              pos += 1
            end
          end
          [table, pos + 1]
        when ARRAY_OPEN
          list = []
          pos += 1
          while pos < bytes.size && bytes[pos] != ARRAY_CLOSE
            if bytes[pos] == VAL
              v, pos = read_value(bytes, pos + 1, depth + 1)
              list << v
            else
              pos += 1
            end
          end
          [list, pos + 1]
        else
          read_string(bytes, pos)
        end
      end
    end
  end
end
