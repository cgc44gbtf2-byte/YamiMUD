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
                   syntax: ["party", "party invite <player>", "party accept | decline", "pchat <message>", "party follow [member]",
                            "party ready check | ready yes|no", "party loot <method>", "party list | join <party>"], text: <<~TEXT
  A party is a group of players adventuring together. 'party' shows who is
  in yours: where they are (if they let you see), how they are, whether
  they are fighting, their role, mount and companions.
  Forming: 'party invite <player>' forms a party and invites them; they
  'party accept' or 'party decline'. 'party list' shows parties looking for
  members and 'party join <party>' joins an open one (or asks the leader).
  'party leave' to go; the leader can 'party kick', 'party disband', hand
  over with 'party leader <member>' and choose assistants with 'party
  promote' and 'party demote'. When a leader leaves or stays away, an
  assistant (or the longest member) takes over.
  Roles: 'party role <role>' labels you (defender, damage, support, healer,
  scout); roles are for coordination and change nothing you can do.
  Talking: 'pchat <message>' (or 'gt'), 'party announce', 'party history'.
  'party ready check' asks everyone; 'party ready yes|no' answers.
  'party target <who>' and 'party mark here' mark for the party.
  Moving: 'party follow' follows the leader (each of you through every
  door and danger on your own); 'party gather', 'party retreat <dir>',
  'party board <vehicle>'.
  Fighting: party members don't attack each other; 'party assist' joins
  the leader's fight or attacks the marked target; 'party protect <member>'
  guards them. Rewards are shared among members who are there and taking
  part ('party rewards'); loot follows the party's method ('party loot':
  free for all, round robin, need before greed, master looter, individual,
  by contribution).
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
