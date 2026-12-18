# frozen_string_literal: true

# Construction and property (docs/CONSTRUCTION.md, docs/PROPERTY.md).
#
# Players build in the waste, never in the capitals: shelters, sandstone
# houses, warehouses, trading posts, workshops, garages, refineries,
# condenser stations, watch towers and outposts, on construction zones laid
# over the open desert and the extraction fields (data/construction.yml).
# A built room is indoors, so it is shelter from the sun and the storms
# (lib/survival.rb). What is built belongs to its builder, under the
# property and territory systems' rules (a settlement's holder decides who
# builds in it). The capitals' rooms are fixed: nobody builds there.

BUILD = ADLib.load("construction").freeze

construction_worker :ad_hired_hands, name: "Hired hands", kind: :npc, rate: 6, wage: { amount: 4 }, max_per_project: 2, max_hours: 12,
                                     description: "Drifters from the camps who'll haul and weld for drams."
construction_worker :ad_builders_guild, name: "Builders' guild crew", kind: :contractor, rate: 15, wage: { amount: 12 }, max_hours: 8,
                                        description: "A Kharn crew with a crane walker.", categories: %w[residential commercial industrial defensive]

BUILD["zones"].each do |id, z|
  construction_zone :"ad_#{id}", name: z["name"], rooms: z["rooms"], wilderness: true, links: z["links"] ? true : false,
                                 barriers: z["barriers"] ? true : false, categories: z["categories"], max_structures: z["max"] || 8,
                                 description: z["description"]
end

def ad_materials(h) = Hash(h).to_h { |k, v| ["ad_catalog:#{k}", v] }

BUILD["blueprints"].each_with_index do |(id, b), i|
  rooms = Array(b["rooms"]).map do |r|
    { key: r["key"], name: r["name"], description: r["description"], attrs: { indoors: true },
      flags: r["flags"], fixtures: r["fixtures"]&.map { |f| "ad_catalog:#{f}" }, exits: r["exits"], restricted: r["restricted"] }.compact
  end
  spec = { name: b["name"], category: b["category"].to_sym, order: i + 1, description: b["description"],
           materials: ad_materials(b["materials"]), work: b["work"], tools: %w[tag:hammer], durability: b["durability"],
           material: b["material"], decay: { amount: b["decay"] || 1, every: 24, weather: { sandstorm: 2, aetherstorm: 1.5 } } }
  spec[:kind] = b["kind"].to_sym if b["kind"]
  spec[:rooms] = rooms unless rooms.empty?
  spec[:functions] = b["functions"] if b["functions"]
  spec[:warfare] = b["warfare"] if b["warfare"]
  spec[:upgrades] = b["upgrades"] if b["upgrades"]
  spec[:door] = b["door"] if b["door"]
  spec[:access] = b["access"] if b["access"]
  spec[:repair] = { materials: ad_materials(b["repair"]) } if b["repair"]
  construction_blueprint :"ad_#{id}", **spec
end

# Structures built give Legacy, like any other accomplishment.
on(:structure_completed) do |e|
  c = e[:owner] || e[:character] || e[:by]
  next unless c.is_a?(YamiMUD::Character)

  api = ADHooks.api(c) or next
  ADLegacy.award(c, api, ADLib.setting(:legacy, :craft_milestone).to_i, "a structure raised")
end

