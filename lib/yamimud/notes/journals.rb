# frozen_string_literal: true

module YamiMUD
  module Notes
    # Personal notes (mixed into Notes::System): a character's journal,
    # in folders (the game's journal_folder definitions, such as journal,
    # backstory, diary, research, quests, and folders of their own).
    # Entries are numbered for good (a deleted entry's number isn't
    # reused). Only their owner reads them; staff only through audited
    # moderation (journal_for_staff).
    module Journals
      def folders_for(c)
        pr = person(c)
        defs = @defs.all(:folder).values.map { |f| [f.id, f.name, f["description"], false] }
        own = pr.folders.map { |id, h| [id, h["name"], nil, true] }
        defs + own
      end

      def folder_id(c, word)
        w = word.to_s.strip.downcase
        return default_folder if w.empty?

        f = folders_for(c).find { |id, name, _, _| id == w || name.to_s.downcase == w } ||
            folders_for(c).find { |id, name, _, _| id.start_with?(w) || name.to_s.downcase.start_with?(w) }
        raise ValidationError, "You have no folder called #{word}." unless f

        f[0]
      end

      def default_folder = @defs.all(:folder).keys.first || "journal"

      def add_folder(c, name)
        pr = person(c)
        name = ANSI.clean_input(name.to_s).squeeze(" ").strip[0, 40]
        raise ValidationError, "Name the folder." if name.empty?

        id = name.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")[0, 30]
        id = "f_#{id}" unless id.match?(/\A[a-z]/)
        raise ValidationError, "You have a folder like that already." if folders_for(c).any? { |fid, n, _, _| fid == id || n.to_s.casecmp?(name) }
        raise ValidationError, "You have enough folders (#{policy('custom_folders')})." if pr.folders.size >= policy("custom_folders").to_i

        pr.folders[id] = { "name" => name }
        dirty_person!(pr)
        id
      end

      def remove_folder(c, word)
        pr = person(c)
        id = folder_id(c, word)
        raise ValidationError, "That folder is the game's own." unless pr.folders.key?(id)
        raise ValidationError, "Empty it first." if pr.journal.values.any? { |e| e["folder"] == id }

        pr.folders.delete(id)
        dirty_person!(pr)
      end

      def journal_entries(c, folder: nil)
        pr = person(c)
        list = pr.journal.values
        list = list.select { |e| e["folder"] == folder } if folder
        list.sort_by { |e| e["n"] }
      end

      def journal_entry(c, num)
        e = person(c).journal[num.to_i]
        raise ValidationError, "You have no journal entry #{num}." unless e

        e
      end

      def journal_write(c, title:, body:, folder: nil)
        active!
        pr = person(c)
        raise ValidationError, "Your journal is full (#{policy('journal_entries')} entries)." if pr.journal.size >= policy("journal_entries").to_i

        fid = folder || default_folder
        fdef = @defs.folder(fid)
        if fdef && fdef["max_entries"] && pr.journal.values.count { |e| e["folder"] == fid } >= fdef["max_entries"]
          raise ValidationError, "#{fdef.name} is full."
        end
        e = { "n" => (pr.jseq += 1), "folder" => fid, "title" => clean_subject(title), "body" => clean_body(body, max: policy("journal_length")),
              "created" => now.round(1) }
        pr.journal[e["n"]] = e
        dirty_person!(pr)
        publish(:journal_written, character: c, entry: e["n"], folder: fid)
        e
      end

      def journal_edit(c, num, title: nil, body: nil, folder: nil)
        pr = person(c)
        e = journal_entry(c, num).dup
        e["title"] = clean_subject(title) if title
        e["body"] = clean_body(body, max: policy("journal_length")) if body
        e["folder"] = folder if folder
        e["edited"] = now.round(1)
        pr.journal[e["n"]] = e
        dirty_person!(pr)
        e
      end

      def journal_delete(c, num)
        pr = person(c)
        journal_entry(c, num)
        pr.journal.delete(num.to_i)
        dirty_person!(pr)
      end

      def journal_search(c, text)
        q = text.to_s.downcase.strip
        raise ValidationError, "Search for what?" if q.empty?

        journal_entries(c).select { |e| e["title"].downcase.include?(q) || e["body"].downcase.include?(q) }
      end

      # Staff reading a character's journal: audited, and only for staff.
      def journal_for_staff(staff, char_id)
        raise ValidationError, "Only staff can do that." unless staff?(staff)

        pr = person(char_id)
        log_moderation(staff, "journal", extra: { "character" => pr.name || char_id })
        pr.journal.values.sort_by { |e| e["n"] }
      end
    end
  end
end
