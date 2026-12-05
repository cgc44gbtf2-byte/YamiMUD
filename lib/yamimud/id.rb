# frozen_string_literal: true

module YamiMUD
  # Identifier helpers.
  #
  # * Builder-authored things (areas, rooms, prototypes) use readable
  #   references of the form "area:key", e.g. "sanctum:hall".
  # * Runtime instances (items, NPCs, characters) receive generated ids that
  #   are unique and roughly time-ordered, e.g. "i-lq2k9x0a3f1".
  module ID
    KEY_PATTERN = /\A[a-z][a-z0-9_]{0,31}\z/
    REF_PATTERN = /\A[a-z][a-z0-9_]{0,31}:[a-z0-9_]{1,32}\z/

    @mutex = Mutex.new
    @last_ms = 0
    @seq = 0

    class << self
      def generate(prefix)
        ms = Process.clock_gettime(Process::CLOCK_REALTIME, :millisecond)
        seq = @mutex.synchronize do
          if ms == @last_ms
            @seq += 1
          else
            @last_ms = ms
            @seq = 0
          end
          @seq
        end
        "#{prefix}-#{ms.to_s(36)}#{seq.to_s(36)}#{SecureRandom.hex(2)}"
      end

      def key?(str) = str.is_a?(String) && KEY_PATTERN.match?(str)
      def ref?(str) = str.is_a?(String) && REF_PATTERN.match?(str)

      def ref(area_key, key) = "#{area_key}:#{key}"

      # Expands "key" to "area:key" when no area is given.
      def qualify(text, default_area)
        text = text.to_s.downcase
        text.include?(":") ? text : "#{default_area}:#{text}"
      end
    end
  end
end
