# frozen_string_literal: true

require_relative "support"

# Writes a real data directory with this release (FIXTURE_OUT): players with
# a companion, money, equipment and a vehicle, saved and shut down cleanly.
class MakeFixture < Minitest::Test
  include IntegrationHelpers

  PACKS = %w[example worldkit rpg resources equipment advancement combat appearance effects vehicles economy companions].freeze

  def test_make
    root = Dir.mktmpdir("fixture")
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    start_engine(root, { "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" } }) do |e|
      e.accounts.create("Keeper", "secret123", role: "owner")
    end
    k = client
    k.expect("Account name:")
    k.cmd("Keeper", "Password:")
    k.cmd("secret123", "Choice:")
    k.cmd("new", "Character name:")
    k.cmd("Kira", "> ")
    pia = new_player("Pia", "Pia")
    pia.cmd("say I am here", "You say")
    log = []
    run = ->(c, line, pat = /> /) { log << "#{line} => #{c.cmd(line, pat, timeout: 10).to_s.strip[-160..]}" }
    run.(k, "companionadmin grant Pia wolf_pup")
    run.(k, "grant Pia 750 crowns")
    run.(k, "spawn armory:steel_sword")
    run.(k, "vehicleadmin spawn motorpool:jeep")
    sleep 0.5
    # (strangers are known by description, not name: the rest through the
    # engine, on its loop thread)
    done = Queue.new
    @engine.completions.push(lambda do
      w = @engine.world
      p = w.players.find { |c| c.name == "Pia" }
      kira = w.players.find { |c| c.name == "Kira" }
      sword = kira.items.find { |i| i.proto_id == "armory:steel_sword" }
      w.transfer(sword, p, reason: :admin)
      @engine.gear.equip(p, sword)
      jeep = @engine.vehicles.vehicles.find { |v| v.proto_id == "motorpool:jeep" }
      @engine.vehicles.set_owner(jeep, p, force: true)
      w.mark_dirty(p)
      w.mark_dirty(jeep)
      done << [sword.id, jeep.id, @engine.vehicles.own(jeep)]
    rescue StandardError => e
      done << e
    end)
    r = done.pop
    raise r if r.is_a?(Exception)

    log << "api: #{r.inspect}"
    run.(pia, "companion")
    run.(pia, "score")
    pia.send_line("quit")
    k.send_line("quit")
    sleep 2
    stop_engine
    out = ENV.fetch("FIXTURE_OUT")
    FileUtils.rm_rf(out)
    FileUtils.cp_r(File.join(root, "data"), out)
    File.write(File.join(out, "..", "fixture-log.txt"), log.join("\n") + "\n")
    puts log
  end
end
