# frozen_string_literal: true

require_relative "bundled_support"

# Shared helpers for the tests of maps, routes and travel (1.1.4): an engine
# with every bundled pack on the test's clock, places made on the spot, and
# players whose client takes Yami.Map.
module MappingSupport
  include BundledSupport

  # A session as the mapping system sees one; its lines and messages are kept.
  class MapSess < NotesSupport::Sess
    attr_accessor :draft_area, :web_ui

    Pro = Struct.new(:gmcp_supports, :width) do
      def method_missing(*) = nil
      def respond_to_missing?(*) = true
    end

    def protocols = (@protocols ||= Pro.new({ "yami.map" => 1 }, 80))
    def closed? = false
    def text = lines.join("\n")
    def sent(name) = gmcps.select { |p, _| p == "Yami.Map.#{name}" }.map(&:last)
  end

  ERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}" if context.to_s.match?(/map|travel|route|overlay|command/)
      super
    end
  end)

  def setup
    super
    full_setup
    ERRORS.clear
  end

  def teardown
    super
    errs = ERRORS.dup
    ERRORS.clear
    assert_empty errs, "exceptions in map code"
  end

  def boot(extra = [], config = {}, **o)
    full_boot(extra, config, **o)
    @m = @engine.mapping
    @m.clock = -> { 1_800_000_000.0 + @t }
    @engine
  end

  # -- places -----------------------------------------------------------------------------------

  def area(key, name = key.capitalize) = @world.areas[key] || @world.create_area(key, name)

  # room("vale:gate", [0, 0, 0], name:, flags:, attrs:)
  def make(id, coords = nil, name: nil, flags: [], attrs: {})
    a, k = id.split(":")
    r = @world.create_room(area(a), k, name || k.tr("_", " ").capitalize)
    r.coords = coords if coords
    flags.each { |f| r.set_flag(f) }
    attrs.each { |n, v| r.set_attr(n, v) }
    a && r
  end

  BACK = { "north" => "south", "south" => "north", "east" => "west", "west" => "east", "up" => "down", "down" => "up", "northeast" => "southwest",
           "southwest" => "northeast", "northwest" => "southeast", "southeast" => "northwest" }.freeze

  def join(from, dir, to, back: BACK[dir], **opts)
    @world.link(rm(from), dir, rm(to), **opts)
    @world.link(rm(to), back, rm(from), **opts) if back
  end

  def rm(id) = id.is_a?(YamiMUD::Room) ? id : (@world.room(id) || flunk("no room #{id}"))
  def num(id) = @engine.room_num(rm(id))

  # A street of n rooms, west to east: "vale:s1" ... joined both ways.
  def street(n, key = "vale", y: 0, prefix: "s")
    (1..n).each { |i| make("#{key}:#{prefix}#{i}", [i, y, 0]) }
    (1...n).each { |i| join("#{key}:#{prefix}#{i}", "east", "#{key}:#{prefix}#{i + 1}") }
  end

  # -- people ------------------------------------------------------------------------------------

  def listen!(c)
    super
    c.session = MapSess.new([], c, [], nil, [])
    s = c.session
    c.define_singleton_method(:send_text) { |t| heard << YamiMUD::ANSI.strip(t.to_s); s.lines << YamiMUD::ANSI.strip(t.to_s) }
    c
  end

  def walker(name = "Aria", at = "vale:s1") = full_char(name, at)

  # Has been there (and seen it).
  def know(c, *ids)
    ids.flatten.each { |id| id.end_with?(":*") ? area(id.delete_suffix(":*")).rooms.each_key { |r| c.explore!(r) } : c.explore!(rm(id).id) }
    c
  end

  # A command, as typed; what it said.
  def type(c, line, wait: 0.1)
    c.session.lines.clear
    @engine.dispatcher.dispatch(c.session, line)
    pump(wait)
    c.session.text
  end

  # Time passes on the game loop, jobs included.
  def pump(seconds = 0.1, step: 0.05)
    (seconds / step).ceil.times do
      @t += step
      20.times { @engine.jobs.run }
      @engine.scheduler.run_due
    end
  end

  def gmcp(c, package, data = {})
    c.session.gmcps.clear
    @engine.events.publish(:gmcp, session: c.session, package: package, data: data)
    pump(0.1)
    c.session.gmcps.map { |p, d| [p.delete_prefix("Yami.Map."), JSON.parse(JSON.generate(d))] }
  end

  def route(c, to, **o) = @m.find_route(c, rm(to), @m.route_options(**o))
  def dirs(c, to, **o) = route(c, to, **o).directions
  def path(c, to, **o) = route(c, to, **o).rooms.map { |r| r.id.split(":").last }

  def no_route(c, to, **o)
    assert_raises(YamiMUD::Mapping::Routes::NoRoute) { route(c, to, **o) }.message
  end

  # Where someone was, room by room, while it lasted.
  def steps_of(c)
    seen = [c.room.id]
    @engine.events.subscribe(:actor_entered, owner: self) { |e| seen << e[:room].id if e[:actor].equal?(c) }
    seen
  end
end
