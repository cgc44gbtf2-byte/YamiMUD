# frozen_string_literal: true

# Parties (docs/PARTIES.md): grouping, party chat, moving together,
# sharing encounters, rewards and loot. This pack switches the party
# system on with five organizational roles and the default policy. Roles
# are labels for coordination: they restrict nothing and grant nothing.
# A game renames, removes or adds roles (configure_party_role,
# remove_party_role, or party_role records in the Studio), sets its own
# party_policy, and declares party_reward types for whatever its
# rewards are (experience as a statistic, a currency, reputation...).
#
# Works alone or with any other packs; combat, resources, equipment,
# companions, vehicles and appearance are used when they are loaded.

help_topic :party, summary: "Adventure together: invite, talk, move and share.", category: :communication,
                   keywords: %w[party group invite pchat follow loot ready role assist leader],
                   commands: [["party", "who is in yours: where, how, fighting or not"], ["party invite <player>", "form a party and invite them"],
                              ["party accept | decline", "answer an invitation"], ["party list", "parties looking for members ('party join <party>')"],
                              ["pchat <message>", "talk to the party (also 'gt')"], ["party follow", "follow the leader"],
                              ["party role <role>", "defender, damage, support, healer or scout"], ["party ready check", "ask everyone ('party ready yes | no')"],
                              ["party assist", "join the leader's fight, or the marked target"], ["party loot <method>", "how loot is shared"],
                              ["party leave", "go (the leader can 'party kick' and 'party disband')"]],
                   examples: [["party invite Aria", "start a party"], ["pchat ready?", "to the party"], ["party loot round robin", "take turns"]],
                   text: <<~TEXT
  Roles are for coordination and change nothing you can do. When a leader
  leaves or stays away, an assistant (or the longest member) takes over.
  Party members don't attack each other. Following takes each of you
  through every door and danger on your own. Rewards are shared among
  members who are there and taking part ('party rewards').
TEXT

party_role :defender, name: "Defender", abbrev: "DEF", color: "{cyan}", order: 1,
                      description: "Draws the attacks and holds the line."
party_role :damage, name: "Damage dealer", abbrev: "DPS", color: "{red}", order: 2,
                    description: "Brings foes down."
party_role :support, name: "Support", abbrev: "SUP", color: "{yellow}", order: 3,
                     description: "Strengthens the party and weakens foes."
party_role :healer, name: "Healer", abbrev: "HEAL", color: "{green}", order: 4,
                    description: "Keeps everyone standing."
party_role :scout, name: "Scout", abbrev: "SCT", color: "{magenta}", order: 5,
                   description: "Goes ahead and finds the way."

party_policy max_size: 6, visibility: :invite
