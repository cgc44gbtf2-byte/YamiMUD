# frozen_string_literal: true

# (1.2.0) The game in the engine's web client (docs/WEB_CLIENT.md): its
# name, words and look, in the colours of rust, sand and aether that the
# ashen theme has everywhere else (lib/presentation.rb), and the game's own
# commands for what is carried.

web_client title: "Ashen Dominion", tagline: "The glass desert remembers everything.", emblem: "AD",
           welcome: "Three civilizations share one burning desert. There are no classes here: you become what you practise.",
           terms: { wallet: "Drams", vehicle: "Mount or machine" },
           channels: { ADNewcomers::CH["name"].to_sym => :general }

web_theme :ashen, name: "Ashen", default: true, base: :dark_fantasy, description: "Rust, sand and aether: the Ashen Dominion's colours.",
                  colors: { background: "#100c09", surface: "#16110d", panel: "#1c1611", raised: "#2a2019", border: "#46331f", border_strong: "#80603c",
                            text: "#efe3cc", muted: "#a99a80", accent: "#e8a75a", accent_text: "#1c1006", link: "#7fd6ea", good: "#9ccc65",
                            warn: "#f2c14e", bad: "#ef7d68", info: "#86c6d8", terminal: "#0d0a08", terminal_text: "#e8dcc6", input: "#130f0c", focus: "#ffc680" },
                  combat: { you_hit: "#e3c48d", hit_you: "#ee8d76", companion: "#8fc7ad", ally: "#8fc7ad", hostile: "#e6a478", others: "#a99a80",
                            heal: "#9ccc65", critical: "#ffd166", miss: "#978a76", dodge: "#9ad0e0", parry: "#9ad0e0", block: "#b7c4cc", absorb: "#93b8d8",
                            interrupt: "#f2c14e", ability: "#7fd6ea", enemy_ability: "#f2a65a", telegraph: "#ffb366", boss: "#f5806f",
                            environment: "#d0a070", vehicle: "#b9b2a4", status: "#cfa8dd", transform: "#cfa8dd", defeat: "#ef7d68", reward: "#ffd166" },
                  text: { black: "#4a3c30", red: "#dd7159", green: "#9cbc6e", yellow: "#d8b06a", blue: "#86abcc", magenta: "#bd98ce", cyan: "#79c2d2", white: "#dacdb6",
                          bblack: "#948570", bred: "#f08a70", bgreen: "#b4da8c", byellow: "#f2c97a", bblue: "#a6c6e2", bmagenta: "#d8b6e5", bcyan: "#94e1f0", bwhite: "#fbf2df" },
                  resources: { health: "#c04a3a", stamina: "#a8772a", energy: "#2f8ea6", hydration: "#3d74b8", aether_exposure: "#7d5fc4",
                               hull: "#7c7468", fuel: "#a8772a", battery: "#3d74b8", reactor_energy: "#2f8ea6", heat: "#c04a3a", shield: "#4b7fc0" }

# What the game's own things are for, beside Inspect, Drop and the rest.
on(:web_actions) do |e|
  i = e[:entity]
  next unless i.is_a?(YamiMUD::Item)

  props = i.props || {}
  mine = []
  if (water = props["ad_water"])
    mine << ["Drink", "drink #{e[:ref]}"]
    mine << ["Fill", "fill #{e[:ref]}"] unless water["consumed"]
  end
  mine << ["Eat", "eat #{e[:ref]}"] if props["ad_food"].is_a?(Hash)
  mine << ["Pitch", "shelter"] if props["ad_shelter"]
  mine << ["Lineage", "heirloom"] if props["ad_heirloom"]
  # (first: what one carries a canteen for)
  e[:actions].insert(1, *mine) if mine.any?
end
