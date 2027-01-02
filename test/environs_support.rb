# frozen_string_literal: true

require_relative "mapping_support"

# Shared helpers for the tests of environments (1.1.5): an engine with every
# bundled pack and the environment packs a test names, places made on the
# spot, and bodies to put into them.
module EnvironsSupport
  include MappingSupport

  # environments_boot("aquatic"): the base pack, that one, and `more`.
  def environs_boot(*packs, more: [], config: {}, own: nil)
    pack("own", own) if own
    boot((%w[environments] + packs + more).uniq + (own ? ["own"] : []), config)
    @env = @engine.environs
    @vs = @engine.vehicles
    @engine
  end

  # A room of a kind: place("vale:deep", :underwater, water_depth: 20)
  def place(id, layer = :surface, coords = nil, flags: [], **attrs)
    make(id, coords, flags: flags, attrs: { "map_layer" => layer.to_s }.merge(attrs.transform_keys(&:to_s)))
  end

  # The same weather in every run.
  # The time of day is the real clock's: held as well, or tests would see less at night.
  def fair_weather!(state = "clear", phase: (ENV["TEST_PHASE"] || "day"))
    @world.environment.define_singleton_method(:weather) { |_room| state }
    @world.environment.define_singleton_method(:phase) { |_room| phase }
    geo!
  end

  def geo! = @world.geo_changed!

  def breath(c) = @rpg.resource_value(c, "breath").to_f
  def health(c) = @rpg.resource_value(c, "health").to_f
  def stamina(c) = @rpg.resource_value(c, "stamina").to_f
  def said(c) = c.heard.join("\n")
  def stage(c, id) = @env.tracks[c]&.stage&.[](id.to_s)

  # A vehicle of a prototype at a place, with someone at its controls (or
  # another position).
  def vessel(proto, at, who = nil, at_pos: nil)
    v = @world.spawn(proto, into: rm(at))
    @vs.prepare(v)
    if who
      pos = at_pos || @vs.positions(v).keys.find { |k| @vs.controls?(v, k) }
      here = (key = @vs.position(v, pos)["room"]) && @vs.interior_room(v, key)
      @world.move_actor(who, here || v.room, silent: true)
      @vs.board(who, v, position: pos)
    end
    v
  end

  def inside(c, v, key) = @world.move_actor(c, @vs.interior_room(v, key), silent: true)

  # A lamp in somebody's hands. A room's light is remembered for a second of the
  # real clock, in which a test does a lot.
  def lamp(c)
    @world.spawn("saltmere:lamp", into: c).tap { @world.appearance.instance_variable_get(:@light_memo)&.clear }
  end

  # A skill at a value.
  def skill(c, id, to)
    @rpg.learn_skill(c, id.to_s, force: true)
    now = @rpg.skill_value(c, id.to_s, :natural).to_f
    @rpg.transaction(c) { |t| t.progress(id.to_s, to - now) } if to > now
    @rpg.after_skill_change(c)
  end

  # An item with environment data in its gear, worn on the back or the head.
  def suit(c, name, slot: "back", gear: {}, **data)
    @suits = @suits.to_i + 1
    a = area("tailor")
    proto = @world.create_prototype(a, "suit#{@suits}", "item",
                                    { "name" => name, "keywords" => name.split,
                                      "gear" => { "category" => "clothing", "slots" => [[slot]], "weight" => 1, "durability" => 100,
                                                  "props" => { "environment" => JSON.parse(JSON.generate(data)) } }.merge(gear) })
    i = @world.spawn(proto.id, into: c)
    @engine.gear.equip(c, i)
    i
  end
end
