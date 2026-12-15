# frozen_string_literal: true

module YamiMUD
  module Notes
    # Who may do what (mixed into Notes::System). One answer for commands,
    # searches, notifications, GMCP and the Studio.
    #
    # A board's `requires` (an access spec) says who may know it at all; its
    # scope where it can be used (anywhere; in its areas; in its rooms;
    # beside one of its objects; its members); and `access` one spec per
    # permission (read, write, reply, edit, delete, pin, lock, archive,
    # moderate). A spec's requirements must all hold:
    #
    #   role      the account's role at least (player, builder, admin, owner)
    #   staff     the policy's staff_role at least
    #   author    the note's own author
    #   characters / accounts   by name
    #   flags     any of these character flags
    #   props     character props equal (a value, or any of a list)
    #   standing  reputation at least, per faction
    #   builders  a builder of the board's area (or an admin)
    #   owners    an owner of the room or object (prop "owner" or "owners": character ids or names)
    #   members   one of the board's members
    #   ic        in character (not flagged "ooc"); false: out of character
    #   rules     board_access_rule hooks (guilds, factions, contracts...)
    #   any       one of these specs
    #
    # Staff (staff_role) may moderate every board but a private one's
    # content, and read every board but private ones and letters, which
    # they reach only through audited moderation.
    module Access
      def role_of(c)
        r = c.respond_to?(:session) && c.session.respond_to?(:account) && c.session.account&.role
        r ||= YamiMUD.best_effort("notes: role") { @engine.accounts.find(c.account_name)&.role } if c.respond_to?(:account_name)
        Permissions.valid_role?(r) ? r.to_s : "player"
      end

      def staff?(c) = c.is_a?(Character) && Permissions.rank(role_of(c)) >= Permissions.rank(policy("staff_role"))

      def spec_for(board, perm) = (board["access"] || {})[perm.to_s] || DEFAULT_ACCESS[perm.to_s] || {}

      # Does `c` meet `spec` (for `board`, `note`)? true, or the reason not.
      def meets(c, spec, board, note: nil, action: nil, place: nil)
        return true if spec.nil? || spec.empty?

        spec.each do |k, v|
          ok = case k.to_s
               when "role" then Permissions.rank(role_of(c)) >= Permissions.rank(v)
               when "staff" then !v || staff?(c)
               when "author" then !v || (note && note.author_id == c.id)
               when "characters" then Array(v).any? { |n| n.to_s.casecmp?(c.name) }
               when "accounts" then c.respond_to?(:account_name) && Array(v).any? { |n| n.to_s.casecmp?(c.account_name.to_s) }
               when "flags" then Array(v).any? { |f| c.flag?(f.to_s) }
               when "props" then v.all? { |pk, pv| prop_match?(c[pk.to_s], pv) }
               when "standing" then v.all? { |f, min| c.respond_to?(:standing) && c.standing(f).to_f >= min.to_f }
               when "builders" then !v || builder_of?(c, board, place)
               when "owners" then !v || owner_of?(c, board, place)
               when "members" then !v || member?(c, board)
               when "ic" then (v == true) != c.flag?("ooc")
               when "rules" then Array(v).all? { |r| rule_ok(c, board, action, r) == true }
               when "any" then Array(v).any? { |s| meets(c, s, board, note: note, action: action, place: place) == true }
               else false
               end
          return "#{board.name} isn't open to you." unless ok
        end
        true
      end

      def prop_match?(have, want) = want.is_a?(Array) ? want.any? { |w| w == have } : want == have

      def member?(c, board) = Array(board["members"]).any? { |m| m.to_s.casecmp?(c.name) }

      def rule_ok(c, board, action, id)
        hook = @defs.hooks[:access_rules][id.to_s] or return "#{board.name} isn't open to you."
        v = guarded("notes access rule #{id}") { hook.call(c, board, action.to_s, @engine.api) }
        v == true ? true : (v.is_a?(String) ? v : "#{board.name} isn't open to you.")
      end

      def builder_of?(c, board, place)
        return true if Permissions.allowed?(role_of(c), "admin")

        acct = YamiMUD.best_effort("notes: account") { @engine.accounts.find(c.account_name) }
        areas = Array(board["areas"]).map { |a| world.areas[a] } + [place&.room&.area || place&.area].compact
        acct && areas.compact.any? { |a| Permissions.can_build_area?(acct, a) }
      end

      # The owners of the place a board is used at: the physical board's
      # "owner"/"owners" props, else its room's.
      def owner_of?(c, _board, place)
        [place, place.respond_to?(:room) ? place.room : nil].compact.any? do |e|
          next false unless e.respond_to?(:[])

          list = Array(e["owners"]) + Array(e["owner"])
          list.any? { |o| o.to_s == c.id || o.to_s.casecmp?(c.name) }
        end
      end

      # -- where a board can be used ----------------------------------------------------------------

      # Where `c` is using a board from: for a physical board, the object
      # they stand by (or carry); for a room board, the room; else nil.
      def place_of(c, board)
        case board["scope"]
        when "object"
          protos = Array(board["objects"])
          room = c.room
          ([*(room&.contents || []), *c.contents]).find { |e| e.respond_to?(:proto_id) && protos.include?(e.proto_id) }
        when "room" then c.room
        when "area" then c.room&.area
        end
      end

      # Whether `c` is where the board can be used (or it allows remote use).
      def within_reach?(c, board)
        return true if board["remote"]

        case board["scope"]
        when "area" then c.room&.area && Array(board["areas"]).include?(c.room.area.key)
        when "room" then c.room && Array(board["rooms"]).include?(c.room.id)
        when "object" then !place_of(c, board).nil?
        else true
        end
      end

      # -- the answer ---------------------------------------------------------------------------------

      # Why `c` may not `perm` on `board` (a note, for note permissions);
      # nil: they may. `here: false` asks whether they could from where
      # the board is (subscriptions, notifications): reach isn't checked.
      def why_not(c, board, perm, note: nil, here: true)
        board = board.is_a?(String) ? @defs.board(board) : board
        return "There is no such board." unless board
        return "Only characters use boards." unless c.is_a?(Character)

        perm = perm.to_s
        staff = staff?(c)
        private_board = board["scope"] == "private"
        # a private board: its members, and whoever its own read rule names
        # (never an empty rule, which would open it to everyone)
        moderating = staff && %w[pin lock archive moderate delete].include?(perm)
        if private_board && !member?(c, board) && !moderating
          read_spec = (board["access"] || {})["read"]
          return "There is no such board." if read_spec.nil? || read_spec.empty? || meets(c, read_spec, board, action: "read") != true
        end
        if board["requires"] && !(staff && !private_board)
          r = meets(c, board["requires"], board, action: perm, place: place_of(c, board))
          return "There is no such board." unless r == true
        end
        return "#{board.name} isn't here." if here && !staff && !within_reach?(c, board)

        place = place_of(c, board)
        # staff: everything on public boards (and moderation of private ones)
        return nil if staff && !private_board
        return nil if staff && %w[pin lock archive moderate delete].include?(perm)

        # moderating implies the lesser moderation rights
        if %w[pin lock archive edit delete].include?(perm) && perm_ok?(c, board, "moderate", nil, place)
          return nil
        end

        r = meets(c, spec_for(board, perm), board, note: note, action: perm, place: place)
        return r unless r == true

        # a note's author edits or deletes only their own unless the spec says otherwise
        if %w[edit delete].include?(perm) && note && !spec_for(board, perm).key?("author") && note.author_id != c.id &&
           !perm_ok?(c, board, "moderate", nil, place)
          return "That isn't yours."
        end
        nil
      end

      def perm_ok?(c, board, perm, note, place)
        meets(c, spec_for(board, perm), board, note: note, action: perm, place: place) == true && !spec_for(board, perm).empty?
      end

      def can?(c, board, perm, note: nil, here: true) = why_not(c, board, perm, note: note, here: here).nil?

      # Raises ValidationError with the reason.
      def check!(c, board, perm, note: nil, here: true)
        why = why_not(c, board, perm, note: note, here: here)
        raise ValidationError, why if why
      end

      # A note `c` may see (its board readable; deleted and archived notes
      # only as their state allows; letters only their own).
      def note_visible?(c, board, note, archived: false, staff_view: false)
        return false unless note
        return letter_party?(c, note) if note.letter?
        return false if note.deleted? && !(staff_view && staff?(c))
        return false if note.archived? && !archived && !(staff_view && staff?(c))

        true
      end

      def letter_party?(c, note) = note.author_id == c.id || Array(note.to).include?(c.id)
    end
  end
end
