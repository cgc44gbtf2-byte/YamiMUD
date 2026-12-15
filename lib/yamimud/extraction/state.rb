# frozen_string_literal: true

module YamiMUD
  module Extraction
    # What a deposit holds now, shared by everyone (docs/EXTRACTION.md#deposits):
    #
    #   q    units left (never below 0, never above capacity)
    #   t    when regeneration was last worked out (wall-clock seconds)
    #   c    seconds carried over towards the next interval regeneration
    #   deg  degradation 0..1 (lower quality, slower regrowth)
    #   x    exhausted for good (an exhaustible deposit that reached 0)
    #   fx   environmental effects in force (their condition names)
    #   out  units ever taken; in units ever regrown; n extractions
    #   low  below its low threshold (announced once)
    #   lx   when it was last extracted from (regen delay counts from it)
    State = Struct.new(:id, :q, :t, :c, :deg, :x, :fx, :out, :in, :n, :low, :lx, keyword_init: true) do
      def self.from_h(id, h)
        h = {} unless h.is_a?(Hash)
        num = ->(v, d = 0.0) { (f = Float(v.to_s, exception: false)) && f.finite? ? f : d }
        new(id: id, q: [num.(h["q"]), 0.0].max, t: num.(h["t"]), c: [num.(h["c"]), 0.0].max,
            deg: num.(h["deg"]).clamp(0.0, 1.0), x: h["x"] == true, fx: Array(h["fx"]).map(&:to_s).first(32),
            out: num.(h["out"]), in: num.(h["in"]), n: num.(h["n"], 0).to_i, low: h["low"] == true, lx: num.(h["lx"]))
      end

      def to_h
        h = { "q" => q.round(4), "t" => t.round(1) }
        h["c"] = c.round(1) if c.positive?
        h["deg"] = deg.round(4) if deg.positive?
        h["x"] = true if x
        h["fx"] = fx unless fx.empty?
        h["out"] = out.round(3) if out.positive?
        h["in"] = self.in.round(3) if self.in.positive?
        h["n"] = n if n.positive?
        h["low"] = true if low
        h["lx"] = lx.round(1) if lx.to_f.positive?
        h
      end
    end

    # A deposit as the game sees it: its definition (a deposit record, or an
    # object's prototype data) merged over its type, where it is, and its
    # state.
    class Deposit
      attr_reader :id, :spec, :place, :shard, :defn
      attr_accessor :state

      def initialize(id, spec, place, shard, defn = nil)
        @id = id
        @spec = spec.freeze
        @place = place.freeze
        @shard = shard
        @defn = defn
      end

      def [](key) = @spec[key.to_s]
      def dig_access(key) = (@spec["access"] || {})[key.to_s]
      def dig_discovery(key) = (@spec["discovery"] || {})[key.to_s]
      def dig_fee(key) = (@spec["fee"] || {})[key.to_s]
      def name = @spec["name"] || "a deposit"
      def capacity = @spec["capacity"].to_f
      def kind = @spec["kind"]
      def object? = @place[0] == :object
      def room_id = @place[0] == :room ? @place[1] : nil
      def area_key = @place[0] == :area ? @place[1] : nil
      def item_id = object? ? @place[1] : nil
      def visibility = @spec["visibility"]
      def hidden? = visibility != "visible"
      def renewable? = kind == "renewable"
      def exhausted? = @state&.x == true
      def remaining = @state ? @state.q : capacity
      def fraction = capacity.positive? ? (remaining / capacity).clamp(0.0, 1.0) : 0.0
    end

    # What one character knows and is doing (persisted per character):
    #
    #   known   {deposit id => {"t", "by", "est", "acc"}} discovered deposits, estimates
    #   proj    the extraction in progress (resumed after a hot reboot)
    class Person
      attr_reader :id
      attr_accessor :name, :known, :proj

      def initialize(id, name = nil)
        @id = id
        @name = name
        @known = {}
        @proj = nil
      end

      def self.from_h(id, h)
        p = new(id, h["name"])
        p.known = (h["known"].is_a?(Hash) ? h["known"] : {}).select { |k, v| k.is_a?(String) && v.is_a?(Hash) }
        p.proj = h["proj"].is_a?(Hash) ? h["proj"] : nil
        p
      end

      def to_h = { "format" => 1, "id" => @id, "name" => @name, "known" => @known, "proj" => @proj }.compact

      def knows?(dep_id) = @known.key?(dep_id.to_s)
    end
  end
end
