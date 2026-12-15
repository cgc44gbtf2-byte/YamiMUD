# frozen_string_literal: true

module YamiMUD
  # Notes and bulletin boards (1.0.0): boards (global, area, room,
  # physical, private, staff, restricted), notes and threads, personal
  # journals, letters between players, physical written items (books,
  # letters, scrolls, signs), a reusable multiline editor, unread
  # tracking, subscriptions, bookmarks, notifications, moderation and the
  # Studio. Genre-independent: in-character and out-of-character boards
  # alike; every board, category, note type, journal folder, writing
  # material and the policy are definitions declared by content packs
  # (Notes::PackDSL) and refined by builders as global records. Without
  # definitions the system is dormant (docs/NOTES.md).
  #
  # The board system does no faction, quest, economy or contract work of
  # its own: other systems reach it through access rules
  # (board_access_rule), note type hooks (note_type_hook), text filters
  # (note_filter), events (note_posted ...) and api.notes.
  module Notes
    COND = { type: :json }.freeze
    # Whether a board definition (a record or a definition's hash) is
    # private: a private scope or a member list. Its identity, members and
    # settings are for staff only, in every listing (docs/NOTES.md#security).
    def self.private_board_record?(rec)
      return false unless rec.is_a?(Hash)

      rec["scope"].to_s == "private" || rec[:scope].to_s == "private" || Array(rec["members"] || rec[:members]).any?
    end

    # The role that may see private boards' definitions.
    def self.staff_role(engine)
      (engine.respond_to?(:notes) && YamiMUD.best_effort("notes: staff role") { engine.notes.policy("staff_role") }) || "admin"
    end

    # The internal board letters live on.
    LETTERS = "_letters"

    SCOPES = %w[global area room object private].freeze
    CLASSES = %w[ooc ic].freeze
    ANONYMOUS = %w[never allowed always].freeze
    NOTIFY = %w[none subscribers eligible].freeze
    # Separate permissions (access specs, docs/NOTES.md#permissions).
    PERMISSIONS = %w[read write reply edit delete pin lock archive moderate].freeze
    DOC_KINDS = %w[book letter scroll sign document note].freeze

    KINDS = {
      category: { record: "note_category", dsl: :note_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "order" => { type: :int }
      } },
      type: { record: "note_type", dsl: :note_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "fields" => { type: :ids },
        "expires_days" => { type: :num, min: 0, max: 36_500 }, "hook" => { type: :id }, "order" => { type: :int }
      } },
      board: { record: "note_board", dsl: :note_board, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "scope" => { type: :choice, in: SCOPES }, "areas" => { type: :ids }, "rooms" => { type: :refs },
        "objects" => { type: :refs }, "remote" => { type: :bool }, "class" => { type: :choice, in: CLASSES },
        "listed" => { type: :bool }, "anonymous" => { type: :choice, in: ANONYMOUS }, "requires" => { type: :hash },
        "access" => { type: :hash }, "members" => { type: :list }, "types" => { type: :ids },
        "retention_days" => { type: :num, min: 0, max: 36_500 }, "archive_days" => { type: :num, min: 0, max: 36_500 },
        "capacity" => { type: :int, min: 1, max: 100_000 }, "max_length" => { type: :int, min: 1, max: 100_000 },
        "max_subject" => { type: :int, min: 1, max: 200 }, "cooldown" => { type: :num, min: 0, max: 86_400 },
        "rate" => { type: :int, min: 0, max: 10_000 }, "notify" => { type: :choice, in: NOTIFY },
        "important" => { type: :bool }, "subscribed" => { type: :bool }, "threads" => { type: :bool },
        "colors" => { type: :bool }, "order" => { type: :int }
      } },
      folder: { record: "journal_folder", dsl: :journal_folder, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "max_entries" => { type: :int, min: 1, max: 10_000 },
        "order" => { type: :int }
      } },
      material: { record: "writing_material", dsl: :writing_material, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "tools" => { type: :refs },
        "consumes" => { type: :hash }, "order" => { type: :int }
      } },
      policy: { record: "notes_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "max_length" => { type: :int, min: 1, max: 100_000 },
        "max_subject" => { type: :int, min: 1, max: 200 }, "max_lines" => { type: :int, min: 1, max: 5000 },
        "cooldown" => { type: :num, min: 0, max: 86_400 }, "rate" => { type: :int, min: 0, max: 10_000 },
        "capacity" => { type: :int, min: 1, max: 100_000 }, "retention_days" => { type: :num, min: 0, max: 36_500 },
        "archive_days" => { type: :num, min: 0, max: 36_500 }, "deleted_days" => { type: :num, min: 0, max: 3650 },
        "edit_minutes" => { type: :num, min: 0, max: 525_600 }, "duplicate_seconds" => { type: :num, min: 0, max: 86_400 },
        "drafts" => { type: :int, min: 0, max: 100 }, "journal_entries" => { type: :int, min: 0, max: 10_000 },
        "journal_length" => { type: :int, min: 1, max: 100_000 }, "custom_folders" => { type: :int, min: 0, max: 100 },
        "letters" => { type: :bool }, "letter_box" => { type: :int, min: 1, max: 10_000 },
        "mentions" => { type: :bool }, "login_summary" => { type: :bool }, "anonymous_name" => { type: :string },
        "page_size" => { type: :int, min: 5, max: 200 }, "reports" => { type: :int, min: 0, max: 10_000 },
        "log_size" => { type: :int, min: 0, max: 100_000 }, "colors" => { type: :bool },
        "staff_role" => { type: :choice, in: Permissions::ROLES }, "protocol" => { type: :bool },
        "documents" => { type: :hash }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "max_length" => 8000, "max_subject" => 80, "max_lines" => 400, "cooldown" => 20.0, "rate" => 30,
      "capacity" => 1000, "retention_days" => 0.0, "archive_days" => 0.0, "deleted_days" => 30.0, "edit_minutes" => 0.0,
      "duplicate_seconds" => 600.0, "drafts" => 10, "journal_entries" => 500, "journal_length" => 8000, "custom_folders" => 10,
      "letters" => true, "letter_box" => 200, "mentions" => true, "login_summary" => true, "anonymous_name" => "Anonymous",
      "page_size" => 15, "reports" => 500, "log_size" => 2000, "colors" => false, "staff_role" => "admin", "protocol" => true,
      # Physical written items (docs/NOTES.md#documents).
      "documents" => { "pages" => 1, "page_length" => 2000, "max_pages" => 200, "material" => nil, "copy_material" => nil }
    }.freeze

    # A board's own settings when it says nothing (the policy's own where it
    # has them).
    BOARD_DEFAULTS = {
      "scope" => "global", "class" => "ooc", "listed" => true, "anonymous" => "never", "remote" => false, "notify" => "subscribers",
      "important" => false, "subscribed" => false, "threads" => true
    }.freeze

    # Who may do what by default ("author": the note's own author; "staff":
    # the policy's staff_role; anything else: an access spec).
    DEFAULT_ACCESS = {
      "read" => {}, "write" => {}, "reply" => {}, "edit" => { "author" => true }, "delete" => { "author" => true },
      "pin" => { "staff" => true }, "lock" => { "staff" => true }, "archive" => { "staff" => true }, "moderate" => { "staff" => true }
    }.freeze

    ACCESS_KEYS = %w[role staff author characters accounts flags props standing builders owners members rules ic any].freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids, :refs then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v)
      return Gear.json_value(v, name) if spec[:type] == :json

      Gear.field(name, spec, v)
    end

    # Studio record form checks (shape only; the rest when the draft is built).
    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        field(k, f, v)
      end
      Registry.check_shape!(kind, rec)
      rec
    end

    # An access spec (docs/NOTES.md#permissions): which keys, of which shape.
    def check_access_spec!(spec, what)
      raise ValidationError, "#{what} must be an object" unless spec.is_a?(Hash)

      spec.each do |k, v|
        raise ValidationError, "#{what}: unknown requirement #{k} (#{ACCESS_KEYS.join(', ')})" unless ACCESS_KEYS.include?(k.to_s)

        case k.to_s
        when "role"
          raise ValidationError, "#{what}.role: one of #{Permissions::ROLES.join(', ')}" unless Permissions.valid_role?(v)
        when "characters", "accounts", "flags", "rules"
          raise ValidationError, "#{what}.#{k} must be a list of names" unless v.is_a?(Array) && v.all? { |x| x.is_a?(String) || x.is_a?(Symbol) }
        when "props", "standing"
          raise ValidationError, "#{what}.#{k} must be an object" unless v.is_a?(Hash)
        when "any"
          raise ValidationError, "#{what}.any must be a list of access specs" unless v.is_a?(Array)

          v.each_with_index { |s, i| check_access_spec!(s, "#{what}.any[#{i}]") }
        when "ic"
          raise ValidationError, "#{what}.ic must be yes or no" unless [true, false].include?(v)
        else
          raise ValidationError, "#{what}.#{k} must be yes or no" unless [true, false].include?(v)
        end
      end
      spec
    end
  end
end
