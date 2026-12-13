# frozen_string_literal: true

module YamiMUD
  module Parties
    # One member of a party: a character (by id; the name is kept for
    # display and for those offline). Position is leader, assistant or
    # member; role an organizational label (party_role), never a class.
    class Member
      attr_accessor :id, :name, :account, :pos, :role, :joined, :online, :since, :follow, :ready, :privacy, :seen

      def initialize(id:, name:, account: nil, pos: "member", role: nil, joined: 0.0, online: true, since: nil,
                     follow: nil, ready: nil, privacy: nil)
        @id = id
        @name = name
        @account = account
        @pos = pos
        @role = role
        @joined = joined
        @online = online
        @since = since
        @follow = follow
        @ready = ready
        @privacy = privacy || {}
      end

      def leader? = @pos == "leader"
      def assistant? = @pos == "assistant"
      def rank = Parties.position_rank(@pos)

      def to_h
        { "id" => @id, "name" => @name, "account" => @account, "pos" => @pos, "role" => @role, "joined" => @joined,
          "online" => @online, "since" => @since, "follow" => @follow, "privacy" => @privacy.empty? ? nil : @privacy, "seen" => @seen }.compact
      end

      def self.from_h(h)
        new(id: h.fetch("id").to_s, name: h.fetch("name").to_s, account: h["account"], pos: POSITIONS.include?(h["pos"]) ? h["pos"] : "member",
            role: h["role"], joined: h["joined"].to_f, online: false, since: h["since"]&.to_f, follow: h["follow"],
            privacy: h["privacy"].is_a?(Hash) ? h["privacy"] : nil).tap { |m| m.seen = h["seen"]&.to_i }
      end
    end

    # A party: its own id (never its leader's), members in joining order,
    # visibility, recruitment, the loot and reward methods chosen, marks, a
    # ready check, recent communication and the instances it holds. Changed
    # only through Parties::System (which validates everything); `rev`
    # counts changes (protocol updates and saving compare it).
    class Party
      attr_accessor :id, :name, :visibility, :recruiting, :loot, :rewards, :master, :rr, :marks, :check, :history,
                    :created, :last_online, :rev, :instances, :props
      attr_reader :members

      def initialize(id:, name: nil, visibility: "invite", created: 0.0)
        @id = id
        @name = name
        @visibility = visibility
        @members = {}
        @recruiting = nil
        @loot = nil
        @rewards = nil
        @master = nil
        @rr = 0
        @marks = {}
        @check = nil
        @history = []
        @created = created
        @last_online = created
        @rev = 0
        @instances = []
        @props = {}
      end

      def touch! = (@rev += 1)
      def member(id) = @members[id.to_s]
      def member?(id) = @members.key?(id.to_s)
      def size = @members.size
      def leader = @members.each_value.find(&:leader?)
      def leader_id = leader&.id
      def assistants = @members.values.select(&:assistant?)
      def online = @members.values.select(&:online)
      def ids = @members.keys

      def add(m)
        @members[m.id] = m
        touch!
        m
      end

      def remove(id)
        m = @members.delete(id.to_s)
        touch! if m
        m
      end

      def display_name = @name.to_s.empty? ? "#{leader&.name || 'A'}'s party" : @name

      def to_h
        { "id" => @id, "name" => @name, "visibility" => @visibility, "members" => @members.values.map(&:to_h),
          "recruiting" => @recruiting, "loot" => @loot, "rewards" => @rewards, "master" => @master, "rr" => @rr,
          "marks" => @marks.empty? ? nil : @marks, "history" => @history.empty? ? nil : @history, "created" => @created,
          "last_online" => @last_online, "instances" => @instances.empty? ? nil : @instances,
          "props" => @props.empty? ? nil : @props }.compact
      end

      def self.from_h(h)
        p = new(id: h.fetch("id").to_s, name: h["name"], visibility: VISIBILITIES.include?(h["visibility"]) ? h["visibility"] : "invite",
                created: h["created"].to_f)
        Array(h["members"]).each do |m|
          next unless m.is_a?(Hash) && m["id"] && m["name"]

          mem = Member.from_h(m)
          p.members[mem.id] = mem unless p.members.key?(mem.id)
        end
        p.recruiting = h["recruiting"].is_a?(Hash) ? h["recruiting"] : nil
        p.loot = h["loot"]
        p.rewards = h["rewards"]
        p.master = h["master"]
        p.rr = h["rr"].to_i
        p.marks = h["marks"].is_a?(Hash) ? h["marks"] : {}
        p.history = Array(h["history"]).select { |x| x.is_a?(Hash) }
        p.last_online = h["last_online"].to_f
        p.instances = Array(h["instances"]).map(&:to_s)
        p.props = h["props"].is_a?(Hash) ? h["props"] : {}
        p
      end
    end
  end
end
