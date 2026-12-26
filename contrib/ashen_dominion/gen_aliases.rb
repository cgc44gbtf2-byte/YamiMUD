# frozen_string_literal: true

# Writes Ashen Dominion's default technique shortcuts
# (content/ashen_dominion/data/technique_aliases.yml): one short word for
# every combat action a player can use, by the action's id.
#
#   ruby contrib/ashen_dominion/gen_aliases.rb           # add shortcuts for new techniques
#   ruby contrib/ashen_dominion/gen_aliases.rb --check   # exit 1 if one is missing or stale
#
# A shortcut once given is kept (players learn them): only techniques
# without one get a new one, and those of techniques that are gone are
# dropped. A new one is the name's initials ("Twin Fang": tf), else the
# initials and more of the last word (tfa), else the first word's start
# (riposte: ri, rip), else initials and a digit; never a command's name,
# alias or the start of a player's command, a direction, a reserved word,
# or another action's.

$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__))
require "yamimud"
require "tmpdir"
require "yaml"

module AshenAliases
  ROOT = File.expand_path("../..", __dir__)
  FILE = File.join(ROOT, "content", "ashen_dominion", "data", "technique_aliases.yml")
  SKIP = /\Aad_syncp_/ # (a synchronized technique's companion half: not typed)
  STOP = %w[the of a an and to in on with].freeze

  module_function

  def boot
    tmp = Dir.mktmpdir("yamimud-aliases")
    cfg = YamiMUD::Config.load(File.join(ROOT, "config", "ashen_dominion.yml"), root: ROOT, overrides: {
                                 "game" => { "content_pinning" => "off" },
                                 "network" => { "host" => "127.0.0.1", "port" => 0 },
                                 "storage" => { "data_dir" => File.join(tmp, "data"), "backup_dir" => File.join(tmp, "b"),
                                                "fallback_dir" => File.join(tmp, "f"), "fsync" => false, "backup_on_shutdown" => false },
                                 "security" => { "landlock" => "off", "hash_workers" => 0 }, "logging" => { "enabled" => false },
                                 "tls" => { "enabled" => false }, "websocket" => { "enabled" => false },
                                 "studio" => { "enabled" => false }, "metrics" => { "http" => { "enabled" => false } },
                                 # (1.0.23) a throwaway engine: no deployment state in the tree
                                 "deployment" => { "enabled" => false }
                               })
    YamiMUD::Log.logger = Logger.new(File::NULL)
    [YamiMUD::Engine.new(cfg).boot!, tmp]
  end

  def eligible(engine)
    engine.combat.defs.all(:action).values.select do |d|
      d.id.start_with?("ad_") && d["users"].to_s != "npcs" && d["uses"].to_s != "natural" && !SKIP.match?(d.id)
    end.sort_by { |d| [d["order"].to_i, d.id] }
  end

  def candidates(name)
    name = name.delete("'’")
    words = name.downcase.gsub(/[^a-z0-9 ]/, " ").split.reject { |w| STOP.include?(w) }
    words = name.downcase.gsub(/[^a-z0-9 ]/, " ").split if words.empty?
    ini = words.map { |w| w[0] }.join
    out = []
    if words.size > 1
      out << ini
      last = words.last
      (2..[last.size, 4].min).each { |k| out << ini[0..-2] + last[0, k] }
      out << words.first[0, 2] + words[1..].map { |w| w[0] }.join
    end
    first = words.first
    (2..[first.size, 6].min).each { |k| out << first[0, k] + (words.size > 1 ? words[1..].map { |w| w[0] }.join : "") }
    (2..[first.size, 6].min).each { |k| out << first[0, k] }
    base = words.size > 1 ? ini : first[0, 3]
    (2..99).each { |i| out << "#{base}#{i}" }
    out.uniq
  end

  def run(check: false)
    engine, tmp = boot
    sc = engine.shortcuts
    old = File.file?(FILE) ? (YAML.safe_load_file(FILE) || {}) : {}
    want = eligible(engine)
    ids = want.map(&:id)
    kept = old.slice(*ids)
    # other packs' defaults, and what is already given
    taken = engine.combat.defs.all(:action).values.reject { |d| d.id.start_with?("ad_") }.flat_map { |d| Array(d["aliases"]).map(&:to_s) }.to_set
    kept.each_value { |w| taken << w }
    player_cmds = engine.commands.available_to("player").map(&:name)
    out = {}
    added = []
    want.each do |d|
      if kept[d.id]
        out[d.id] = kept[d.id]
        next
      end
      word = candidates(d.name).find do |w|
        !taken.include?(w) && sc.unusable_word(w).nil? && player_cmds.none? { |c| c.start_with?(w) }
      end
      raise "no shortcut left for #{d.name}" unless word

      taken << word
      out[d.id] = word
      added << "#{word} #{d.name}"
    end
    dropped = old.keys - ids
    engine.shutdown!
    FileUtils.rm_rf(tmp)
    if check
      problems = []
      problems << "#{added.size} technique(s) without a shortcut: #{added.first(5).join('; ')}" unless added.empty?
      problems << "#{dropped.size} shortcut(s) of techniques that are gone: #{dropped.first(5).join(', ')}" unless dropped.empty?
      return problems
    end
    header = "# Ashen Dominion's default technique shortcuts (1.0.16), by the action's id.\n" \
             "# Written by contrib/ashen_dominion/gen_aliases.rb: a shortcut once given is kept.\n" \
             "# Players' own ('alias <word> <technique>') come first; these are the defaults.\n"
    File.write(FILE, header + out.sort_by { |id, _| ids.index(id) }.map { |id, w| "#{id}: #{w}\n" }.join)
    puts "#{out.size} shortcuts (#{added.size} new, #{dropped.size} dropped) in #{FILE.sub("#{ROOT}/", '')}"
    []
  end
end

if $PROGRAM_NAME == __FILE__
  problems = AshenAliases.run(check: ARGV.include?("--check"))
  if problems.empty?
    puts "technique shortcuts are up to date" if ARGV.include?("--check")
  else
    problems.each { |p| warn p }
    exit 1
  end
end
