# frozen_string_literal: true

module YamiMUD
  module Parties
    # Creating, inviting, joining, leaving, removing and disbanding;
    # leaders, assistants and roles; visibility and recruitment; who leads
    # when a leader goes (mixed into Parties::System). Every method checks
    # everything itself: commands, the Studio and scripts all come here.
    # Refusals raise ValidationError with the reason in words.
    module Management
      NAME_OK = /\A[\p{L}\p{N}][\p{L}\p{N} '\-.]*\z/

      # -- creating ------------------------------------------------------------------------------

      def create(char, name: nil, visibility: nil)
        active!
        raise ValidationError, "You are already in a party." if in_party?(char)

        check_joinable!(char, nil)
        p = Party.new(id: ID.generate("pt"), name: clean_name(name), visibility: visibility_or_default(visibility), created: now)
        p.add(member_for(char, "leader"))
        @parties[p.id] = p
        index!(p)
        @stats[:created] += 1
        publish(:party_created, party: p, leader: char)
        record(p, "notice", nil, "#{char.name} formed the party.")
        dirty!(p)
        p
      end

      def member_for(char, pos)
        role = @defs.all(:role).values.find { |r| r["default"] }&.id
        Member.new(id: char.id, name: char.name, account: char.respond_to?(:account_name) ? char.account_name : nil,
                   pos: pos, role: role, joined: now, online: char.respond_to?(:online?) ? char.online? : true)
      end

      def clean_name(name)
        n = ANSI.strip(name.to_s).gsub(/[{}]/, "").gsub(ANSI::CONTROL, "").gsub(/\s/, " ").squeeze(" ").strip
        return nil if n.empty?

        max = policy("name_length").to_i
        raise ValidationError, "Party names can't be set in this game." if max.zero?
        raise ValidationError, "A party name is at most #{max} characters." if n.length > max
        raise ValidationError, "A party name uses letters, digits, spaces and ' - ." unless NAME_OK.match?(n)

        n
      end

      def visibility_or_default(v)
        v = v.to_s.downcase
        return policy("visibility") if v.empty?
        raise ValidationError, "Visibility: #{VISIBILITIES.join(', ')}." unless VISIBILITIES.include?(v)

        v
      end

      # -- requirements --------------------------------------------------------------------------

      # Whether a character may be in (this) party: the policy's
      # requirements (Gear::Conditions) and every party_requirement hook.
      def joinable?(char, party, action: :join)
        cond = policy("requirements")
        if cond.is_a?(Hash) && !cond.empty?
          ok, why = Gear::Conditions.check(@engine, char, cond)
          return why || "You don't meet this game's requirements for parties." unless ok
        end
        @defs.hooks[:requirements].each do |id, hook|
          v = guarded("party requirement #{id}") { hook.call(char, party, { action: action }, @engine.api) }
          return v if v.is_a?(String)
          return "You can't do that (#{id})." if v == false
        end
        nil
      end

      def check_joinable!(char, party)
        why = joinable?(char, party)
        raise ValidationError, why if why
      end

      # Members, and (where the policy says so) their active companions.
      def occupied(party)
        n = party.size
        return n unless policy("companions_count")

        cs = @engine.companions
        return n unless cs.enabled?

        n + online_chars(party).sum { |c| YamiMUD.best_effort("parties: companions") { cs.companions_of(c, "active").size } || 0 }
      end

      def full?(party, extra = 1) = occupied(party) + extra > policy("max_size").to_i

      # -- invitations ---------------------------------------------------------------------------

      def invite(inviter, target)
        active!
        raise ValidationError, "Invite whom?" unless target.is_a?(Character)
        raise ValidationError, "You can't invite yourself." if target.equal?(inviter)
        raise ValidationError, "#{target.name} isn't online." unless target.online?

        p = party_of(inviter) || create(inviter)
        require!(p, inviter, "invite")
        raise ValidationError, "#{target.name} is already in your party." if p.member?(target.id)
        raise ValidationError, "#{target.name} is already in a party." if in_party?(target)
        raise ValidationError, "Your party is full (#{policy('max_size')})." if full?(p)

        t = now
        if (cd = @declines[[inviter.id, target.id]]) && cd > t
          raise ValidationError, "#{target.name} declined you recently; wait #{(cd - t).ceil}s."
        end
        log = (@invite_log[inviter.id] ||= [])
        log.reject! { |x| x < t - 60 }
        raise ValidationError, "You are sending invitations too quickly." if log.size >= policy("invite_rate").to_i

        mine = (@invites[target.id] ||= {})
        if !mine.key?(p.id) && mine.size >= policy("max_pending").to_i
          raise ValidationError, "#{target.name} has too many invitations waiting."
        end
        if (why = joinable?(target, p))
          raise ValidationError, "#{target.name} can't join: #{why.sub(/\AYou /, 'they ')}"
        end
        log << t
        fresh = !mine.key?(p.id)
        mine[p.id] = { "by" => inviter.id, "by_name" => inviter.name, "at" => t, "until" => t + policy("invite_seconds").to_f }
        p.props.fetch("requests", {}).delete(target.id)
        tell(target, "{yellow}#{inviter.name} invites you to join #{p.display_name}. " \
                     "Type '#{cmd('accept')}' or '#{cmd('decline')}'#{" (#{(policy('invite_seconds').to_f / 60).ceil} min)" if fresh}.{x}")
        tell(inviter, "You invite #{target.name} to the party.")
        publish(:party_invited, party: p, inviter: inviter, target: target)
        @stats[:invites] += 1
        protocol_dirty_char(target)
        schedule_deadlines
        p
      end

      # The invitations waiting for a character: [[party, invite], ...], newest first.
      def invites_for(char)
        (@invites[char.id] || {}).filter_map { |pid, i| (p = @parties[pid]) && i["until"] > now ? [p, i] : nil }
                                 .sort_by { |_, i| -i["at"] }
      end

      def pick_invite(char, word)
        list = invites_for(char)
        raise ValidationError, "You have no party invitations." if list.empty?
        return list.first if word.to_s.strip.empty?

        w = word.to_s.downcase.strip
        list.find { |p, i| p.id == w || i["by_name"].to_s.downcase.start_with?(w) || p.display_name.downcase.start_with?(w) } or
          raise ValidationError, "You have no invitation from #{word}."
      end

      def accept(char, word = nil)
        active!
        raise ValidationError, "You are already in a party." if in_party?(char)

        p, = pick_invite(char, word)
        raise ValidationError, "#{p.display_name} is full." if full?(p)

        check_joinable!(char, p)
        @invites.delete(char.id)
        join!(p, char, via: "invite")
      end

      def decline(char, word = nil)
        p, i = pick_invite(char, word)
        @invites[char.id].delete(p.id)
        @invites.delete(char.id) if @invites[char.id].empty?
        @declines[[i["by"], char.id]] = now + policy("invite_cooldown").to_f
        @declines.delete_if { |_, u| u < now } if @declines.size > 1000
        inviter = world&.players&.find { |c| c.id == i["by"] }
        tell(inviter, "#{char.name} declines your invitation.") if inviter
        tell(char, "You decline the invitation to #{p.display_name}.")
        publish(:party_invite_declined, party: p, target: char, inviter: inviter)
        protocol_dirty_char(char)
        p
      end

      def expire_invites(t)
        @invites.each do |cid, by|
          gone = by.select { |pid, i| i["until"] <= t || !@parties.key?(pid) }
          gone.each do |pid, i|
            by.delete(pid)
            p = @parties[pid]
            publish(:party_invite_expired, party: p, target_id: cid, inviter_id: i["by"]) if p
          end
          protocol_dirty_char(world&.players&.find { |c| c.id == cid }) unless gone.empty?
        end
        @invites.delete_if { |_, by| by.empty? }
      end

      # -- joining -------------------------------------------------------------------------------

      # A listed party: public parties are joined at once; invitation-only
      # ones get a request their leader and assistants see; private ones
      # aren't listed (an invitation is the only way in).
      def join(char, word)
        active!
        raise ValidationError, "You are already in a party." if in_party?(char)

        p = find_listed(word) or raise ValidationError, "There is no open party called #{word}."
        raise ValidationError, "#{p.display_name} is full." if full?(p)

        check_joinable!(char, p)
        return join!(p, char, via: "public") if p.visibility == "public"

        req = (p.props["requests"] ||= {})
        req.delete_if { |_, u| u < now }
        raise ValidationError, "You have already asked to join #{p.display_name}." if req.key?(char.id)
        raise ValidationError, "#{p.display_name} has too many requests waiting." if req.size >= 20

        req[char.id] = now + policy("invite_seconds").to_f
        online_chars(p).select { |c| allowed?(p, c, "invite") }.each do |c|
          tell(c, "{yellow}[Party] #{char.name} asks to join. '#{cmd('invite')} #{char.name.downcase}' to let them in.{x}")
        end
        tell(char, "You ask to join #{p.display_name}.")
        publish(:party_join_requested, party: p, character: char)
        dirty!(p, protocol: false)
        p
      end

      def find_listed(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        list = listed
        list.find { |p| p.id == w } || list.find { |p| p.display_name.downcase == w } ||
          list.find { |p| p.leader&.name.to_s.downcase == w } || list.find { |p| p.display_name.downcase.start_with?(w) } ||
          (w.length >= 3 && list.find { |p| p.display_name.downcase.split.include?(w) })
      end

      # Recruitment listings: public parties, and invitation-only ones that
      # are recruiting. (Private parties are never listed.)
      def listed
        @parties.values.select { |p| p.visibility == "public" || (p.visibility == "invite" && p.recruiting) }
      end

      def join!(p, char, via:)
        raise ValidationError, "You are already in a party." if in_party?(char)

        m = p.add(member_for(char, "member"))
        m.seen = p.props["hseq"].to_i # (history from here on is theirs)
        @by_char[char.id] = p.id
        p.props["requests"]&.delete(char.id)
        @stats[:joins] += 1
        notify(p, "#{char.name} joins the party.", except: char)
        tell(char, "You join #{p.display_name}.")
        publish(:party_member_joined, party: p, character: char, via: via)
        dirty!(p)
        m
      end

      # -- leaving and removal -------------------------------------------------------------------

      def leave(char)
        p = require_party!(char)
        remove_member(p, char.id, reason: "left")
        tell(char, "You leave the party.")
        p
      end

      def kick(actor, word)
        p = require_party!(actor)
        require!(p, actor, "kick")
        m = find_member(p, word) or raise ValidationError, "No one called #{word} is in your party."
        raise ValidationError, "Use '#{cmd('leave')}' to leave." if m.id == actor.id
        raise ValidationError, "You can't remove #{m.name}." if m.rank >= p.member(actor.id).rank

        remove_member(p, m.id, reason: "kicked", by: actor)
        m
      end

      # Removes a member for any reason; the party carries on without them
      # (a new leader if needed) or ends with no one left.
      def remove_member(p, id, reason:, by: nil)
        m = p.remove(id) or return nil
        @by_char.delete(m.id)
        p.members.each_value { |x| x.follow = nil if x.follow == m.id }
        p.master = nil if p.master == m.id
        p.check&.fetch("answers", {})&.delete(m.id)
        c = present_char(m)
        tell(c, "{yellow}You have been removed from the party#{" by #{by.name}" if by}.{x}") if c && reason == "kicked"
        tell(c, "You are no longer in the party.") if c && %w[expired admin].include?(reason)
        notify(p, "#{m.name} #{{ 'left' => 'leaves', 'kicked' => 'is removed from', 'expired' => 'drops out of',
                                 'admin' => 'is removed from' }.fetch(reason, 'leaves')} the party.")
        instance_member_left(p, m.id)
        publish(:party_member_left, party: p, member_id: m.id, name: m.name, reason: reason, by: by)
        @stats[:leaves] += 1
        protocol_clear(c) if c
        if p.members.empty?
          disband!(p, reason: "empty")
        else
          succession!(p, "left") if m.leader?
          dirty!(p)
        end
        m
      end

      def disband(actor)
        p = require_party!(actor)
        raise ValidationError, "Only the party's leader can disband it." unless p.member(actor.id).leader?

        disband!(p, reason: "disbanded", by: actor)
      end

      def disband!(p, reason:, by: nil)
        return unless @parties.delete(p.id)

        chars = present_chars(p)
        p.ids.each { |id| @by_char.delete(id) }
        @invites.each_value { |by_p| by_p.delete(p.id) }
        @invites.delete_if { |_, by_p| by_p.empty? }
        @rolls.delete_if { |_, r| r["party"] == p.id && (release_roll_items(r) || true) }
        p.instances.each { |k| @instances.delete(k) }
        chars.each do |c|
          tell(c, "{yellow}[Party] The party is disbanded#{" by #{by.name}" if by && !by.equal?(c)}.{x}") unless reason == "empty"
          protocol_clear(c)
        end
        publish(:party_disbanded, party: p, reason: reason, by: by)
        @stats[:disbanded] += 1
        @save_dirty = true
        @save_task ||= @engine.scheduler.after(2.0, owner: :parties, name: "parties.save") { save }
        schedule_deadlines
        p
      end

      # -- leadership ----------------------------------------------------------------------------

      def set_leader(actor, word)
        p = require_party!(actor)
        raise ValidationError, "Only the party's leader can hand over leadership." unless p.member(actor.id).leader?

        m = find_member(p, word) or raise ValidationError, "No one called #{word} is in your party."
        raise ValidationError, "You already lead the party." if m.id == actor.id
        raise ValidationError, "#{m.name} isn't online." unless char_of(m)

        change_leader!(p, m, reason: "transfer", by: actor)
      end

      def change_leader!(p, m, reason:, by: nil)
        old = p.leader
        old.pos = (p.assistants.size < policy("max_assistants").to_i ? "assistant" : "member") if old
        m.pos = "leader"
        p.master = nil if p.master && old && p.master == old.id
        notify(p, "#{m.name} now leads the party#{' (the leader is away)' if reason == 'succession'}.")
        publish(:party_leader_changed, party: p, leader_id: m.id, name: m.name, was_id: old&.id, reason: reason, by: by)
        dirty!(p)
        m
      end

      # The next leader: an online assistant, then an online member (the
      # longest in the party first); if no one is online, an offline one
      # (it changes again when someone comes back).
      def succession!(p, _why)
        cands = p.members.values.reject(&:leader?)
        return if cands.empty?

        pick = cands.select(&:online).min_by { |m| [-m.rank, m.joined] } || cands.min_by { |m| [-m.rank, m.joined] }
        change_leader!(p, pick, reason: "succession")
      end

      def promote(actor, word)
        p = require_party!(actor)
        raise ValidationError, "Only the party's leader can choose assistants." unless p.member(actor.id).leader?

        m = find_member(p, word) or raise ValidationError, "No one called #{word} is in your party."
        raise ValidationError, "#{m.name} already #{m.leader? ? 'leads' : 'assists'}." unless m.pos == "member"
        raise ValidationError, "The party has as many assistants as it may (#{policy('max_assistants')})." if p.assistants.size >= policy("max_assistants").to_i

        m.pos = "assistant"
        notify(p, "#{m.name} is now an assistant leader.")
        publish(:party_assistant_changed, party: p, member_id: m.id, name: m.name, assistant: true, by: actor)
        dirty!(p)
        m
      end

      def demote(actor, word)
        p = require_party!(actor)
        raise ValidationError, "Only the party's leader can do that." unless p.member(actor.id).leader?

        m = find_member(p, word) or raise ValidationError, "No one called #{word} is in your party."
        raise ValidationError, "#{m.name} isn't an assistant." unless m.assistant?

        m.pos = "member"
        notify(p, "#{m.name} is no longer an assistant leader.")
        publish(:party_assistant_changed, party: p, member_id: m.id, name: m.name, assistant: false, by: actor)
        dirty!(p)
        m
      end

      # -- roles ---------------------------------------------------------------------------------

      # An organizational label: yours to choose, or set by those with the
      # "role" permission. It changes nothing a character can do.
      def set_role(actor, word, role_word)
        p = require_party!(actor)
        raise ValidationError, "This game has no party roles." if @defs.all(:role).empty?

        m = word.to_s.strip.empty? ? p.member(actor.id) : find_member(p, word)
        raise ValidationError, "No one called #{word} is in your party." unless m

        require!(p, actor, "role") unless m.id == actor.id
        role = nil
        unless %w[none clear off -].include?(role_word.to_s.downcase.strip)
          r = @defs.find(:role, role_word) or raise ValidationError, "Roles: #{@defs.all(:role).values.map(&:name).join(', ')}."
          if r["max"] && p.members.values.count { |x| x.role == r.id && x.id != m.id } >= r["max"]
            raise ValidationError, "The party already has #{r['max']} #{r.name}#{'s' unless r['max'] == 1}."
          end
          role = r.id
        end
        was = m.role
        m.role = role
        notify(p, role ? "#{m.name} takes the #{@defs.role(role).name} role." : "#{m.name} sets no role.")
        publish(:party_role_changed, party: p, member_id: m.id, name: m.name, role: role, was: was, by: actor)
        dirty!(p)
        m
      end

      # -- settings ------------------------------------------------------------------------------

      def set_visibility(actor, v)
        p = require_party!(actor)
        require!(p, actor, "visibility")
        p.visibility = visibility_or_default(v)
        p.recruiting = nil if p.visibility == "private"
        notify(p, "The party is now #{p.visibility == 'invite' ? 'invitation-only' : p.visibility}.")
        publish(:party_policy_changed, party: p, setting: "visibility", value: p.visibility, by: actor)
        dirty!(p)
        p
      end

      def recruit(actor, note)
        p = require_party!(actor)
        require!(p, actor, "recruit")
        if %w[off stop none].include?(note.to_s.downcase.strip)
          p.recruiting = nil
        else
          raise ValidationError, "A private party can't recruit (make it public or invitation-only)." if p.visibility == "private"

          text = ANSI.strip(note.to_s).gsub(/[{}]/, "").gsub(ANSI::CONTROL, "").gsub(/\s/, " ").strip[0, 120]
          p.recruiting = { "note" => text, "since" => now.round(1) }
        end
        notify(p, p.recruiting ? "The party is recruiting#{": #{p.recruiting['note']}" unless p.recruiting['note'].empty?}." : "The party stops recruiting.")
        publish(:party_policy_changed, party: p, setting: "recruiting", value: p.recruiting, by: actor)
        dirty!(p)
        p
      end

      def rename(actor, name)
        p = require_party!(actor)
        raise ValidationError, "Only the party's leader can name it." unless p.member(actor.id).leader?

        p.name = clean_name(name)
        notify(p, "The party is now called #{p.display_name}.")
        dirty!(p)
        p
      end

      # -- connections ---------------------------------------------------------------------------

      def logged_in(char)
        p = party_of(char) or return
        m = p.member(char.id)
        unless m && m.name == char.name
          @by_char.delete(char.id)
          return
        end
        m.online = true
        m.since = nil
        p.last_online = now
        notify(p, "#{char.name} is back.", except: char, record: false)
        if p.leader.nil? || (!char_of(p.leader) && p.leader.since && now - p.leader.since >= policy("leader_grace").to_f)
          succession!(p, "back")
        end
        dirty!(p)
        protocol_force(char)
      end

      def logged_out(char, linkdead: false)
        p = party_of(char) or return
        m = p.member(char.id) or return
        return unless m.online

        m.online = false
        m.since = now
        p.last_online = now
        notify(p, "#{char.name} #{linkdead ? 'has lost their link' : 'has left the game'}.", except: char, record: false)
        succession!(p, "away") if m.leader? && policy("leader_grace").to_f.zero? && !p.online.empty?
        dirty!(p)
      end

      def offline_deadlines(p, t)
        lg = policy("leader_grace").to_f
        mg = policy("member_grace").to_f
        ex = policy("expire_seconds").to_f
        if ex.positive? && p.online.empty? && p.last_online + ex <= t
          disband!(p, reason: "expired")
          return
        end
        if mg.positive?
          p.members.values.select { |m| !m.online && m.since && m.since + mg <= t }.each do |m|
            remove_member(p, m.id, reason: "expired")
            return unless @parties.key?(p.id)
          end
        end
        ld = p.leader
        return unless ld && !ld.online && ld.since && ld.since + lg <= t && !p.online.empty?

        succession!(p, "away")
      end

      # -- admin -------------------------------------------------------------------------------

      # Staff (the Studio): no party permissions apply; audited by the caller.
      def admin_action(p, action, arg = nil)
        case action
        when "disband" then disband!(p, reason: "admin")
        when "kick"
          m = p.member(arg.to_s) || find_member(p, arg) or raise ValidationError, "no such member"
          remove_member(p, m.id, reason: "admin")
        when "leader"
          m = p.member(arg.to_s) || find_member(p, arg) or raise ValidationError, "no such member"
          change_leader!(p, m, reason: "admin")
        when "clear_marks"
          p.marks.clear
          dirty!(p)
        when "cancel_check"
          p.check = nil
          dirty!(p)
        else raise ValidationError, "unknown action #{action}"
        end
        p
      end
    end
  end
end
