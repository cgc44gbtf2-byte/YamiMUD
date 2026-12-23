# frozen_string_literal: true

require "digest"
require "json"

module YamiMUD
  module Notes
    # Prototype data "writable" (item prototypes), checked when a
    # prototype is built (docs/NOTES.md#documents):
    #
    #   "writable": { "kind": "letter", "pages": 2, "page_length": 1500, "title": "a letter",
    #                 "text": ["first page", "second page"], "readonly": false, "permanent": false,
    #                 "copyable": true, "sealable": true, "signable": true, "material": "ink" }
    WRITABLE_KEYS = %w[kind pages page_length title text readonly permanent copyable sealable signable material].freeze

    module_function

    def check_writable!(v)
      raise ValidationError, "writable must be an object" unless v.is_a?(Hash)

      v = v.transform_keys(&:to_s)
      bad = v.keys - WRITABLE_KEYS
      raise ValidationError, "writable: unknown field #{bad.join(', ')} (#{WRITABLE_KEYS.join(', ')})" unless bad.empty?
      raise ValidationError, "writable.kind: one of #{DOC_KINDS.join(', ')}" if v["kind"] && !DOC_KINDS.include?(v["kind"].to_s)
      %w[pages page_length].each do |k|
        next unless v.key?(k)
        raise ValidationError, "writable.#{k} must be 1 to 100000" unless v[k].is_a?(Integer) && v[k].between?(1, 100_000)
      end
      %w[readonly permanent copyable sealable signable].each do |k|
        raise ValidationError, "writable.#{k} must be true or false" if v.key?(k) && ![true, false].include?(v[k])
      end
      raise ValidationError, "writable.title must be text" if v.key?("title") && !v["title"].is_a?(String)
      if v.key?("text") && !(v["text"].is_a?(String) || (v["text"].is_a?(Array) && v["text"].all? { |x| x.is_a?(String) }))
        raise ValidationError, "writable.text must be text or a list of pages"
      end
      raise ValidationError, "writable.material must be a writing_material id" if v["material"] && !Gear::ID.match?(v["material"].to_s)

      v
    end

    # Physical written items (mixed into Notes::System): books, letters,
    # scrolls, signs and documents are items whose prototype (or own
    # "writable" prop) says they can hold writing. What is written lives on
    # the item (its "doc" prop): it travels, is given, stored, sold and
    # saved with it, and every inventory, ownership and binding rule of the
    # item applies. Reading needs the item at hand (carried or in the
    # room); writing, signing, sealing and copying need it carried, and the
    # writing material the item or the policy asks for (tools carried,
    # supplies used up). Read-only items can't be written; permanent ones
    # can't be changed once written; sealed ones can't be read until the
    # seal is broken, which shows.
    module Documents
      DOC = "doc"

      def writable(item)
        return nil unless item.is_a?(Item)

        spec = item["writable"] || world.prototype(item.proto_id)&.[]("writable")
        return nil unless spec.is_a?(Hash)

        base = policy("documents") || {}
        { "kind" => "document", "pages" => base["pages"] || 1, "page_length" => base["page_length"] || 2000,
          "copyable" => true, "signable" => true, "sealable" => false, "material" => base["material"] }.merge(spec)
      end

      def doc_of(item) = (item[DOC].is_a?(Hash) ? item[DOC] : {})

      # (1.0.14) The contents page of a read-only book: only content (never a
      # player) writes one, so it may carry links.
      def contents_of(item)
        c = doc_of(item)["contents"]
        c.is_a?(String) && !c.strip.empty? && writable(item)&.[]("readonly") ? c : nil
      end

      def pages_of(item)
        w = writable(item) || {}
        pages = doc_of(item)["pages"] || Array(w["text"])
        pages = [pages] if pages.is_a?(String)
        n = [w["pages"].to_i, pages.size, 1].max
        Array.new(n) { |i| pages[i].to_s }
      end

      def doc_title(item) = doc_of(item)["title"] || writable(item)&.[]("title") || item.name

      # What a signature vouches for: the title and every page. A signature
      # records it when made; one whose digest no longer matches (the
      # content was changed some other way) is shown as void.
      def content_digest(title, pages)
        Digest::SHA256.hexdigest(JSON.generate([title.to_s, Array(pages).map(&:to_s)]))[0, 24]
      end

      def doc_digest(item) = content_digest(doc_title(item), pages_of(item))

      # A signature still stands when it vouches for the content as it is
      # (signatures from before digests were kept stand as made).
      def signature_valid?(sig, digest) = !sig.key?("digest") || sig["digest"] == digest

      def signatures_of(item)
        dg = doc_digest(item)
        Array(doc_of(item)["signatures"]).map { |s| s.merge("valid" => signature_valid?(s, dg)) }
      end
      def written?(item) = pages_of(item).any? { |p| !p.strip.empty? }
      def sealed?(item) = (s = doc_of(item)["seal"]).is_a?(Hash) && !s["broken"]

      def doc!(item)
        w = writable(item)
        raise ValidationError, "There is nothing to read or write on #{item.respond_to?(:name) ? item.name : 'that'}." unless w

        w
      end

      def carried?(c, item) = c.contents.include?(item)
      def at_hand?(c, item) = c.contents.include?(item) || c.room&.contents&.include?(item)

      def set_doc(item, changes)
        d = doc_of(item).merge(changes).compact
        item[DOC] = d
        world.mark_dirty(item) if world.respond_to?(:mark_dirty)
        d
      end

      # [title, [page texts], signatures, seal]
      def read_doc(c, item)
        doc!(item)
        raise ValidationError, "You can't see that." unless at_hand?(c, item)
        raise ValidationError, "#{item.name.capitalize} is sealed. 'unseal' it to read it." if sealed?(item)

        publish(:document_read, character: c, item: item)
        [doc_title(item), pages_of(item), signatures_of(item), doc_of(item)["seal"]]
      end

      # Why `c` can't write page `page` of `item` (raises), and the material.
      def check_writing!(c, item, page)
        w = doc!(item)
        raise ValidationError, "You need to be holding #{item.name} to write on it." unless carried?(c, item)
        raise ValidationError, "#{item.name.capitalize} can't be written on." if w["readonly"]
        raise ValidationError, "#{item.name.capitalize} is sealed." if sealed?(item)
        raise ValidationError, "#{item.name.capitalize} is written for good." if w["permanent"] && written?(item)

        max = [w["pages"].to_i, 1].max
        raise ValidationError, "#{item.name.capitalize} has #{max} page#{'s' if max > 1}." unless page.between?(1, max)

        material!(c, w["material"])
      end

      # The material a writing needs: a tool carried (any of them) and the
      # supplies it uses (carried, used up when the writing is done).
      def material!(c, id)
        return nil unless id

        m = @defs.material(id) or return nil
        tools = Array(m["tools"])
        if !tools.empty? && c.contents.none? { |i| i.respond_to?(:proto_id) && tools.include?(i.proto_id) }
          raise ValidationError, "You need #{m.name.downcase} to write."
        end
        (m["consumes"] || {}).each do |ref, n|
          have = c.contents.select { |i| i.respond_to?(:proto_id) && i.proto_id == ref }.sum { |i| Gear::ItemData.qty(i) }
          raise ValidationError, "You need #{m.name.downcase} to write." if have < n
        end
        m
      end

      def use_material(c, m)
        return unless m

        (m["consumes"] || {}).each do |ref, n|
          left = n
          c.contents.select { |i| i.respond_to?(:proto_id) && i.proto_id == ref }.each do |i|
            break if left <= 0

            left -= @engine.gear.enabled? ? @engine.gear.take_units(i, left) : (world.destroy(i) && 1).to_i
          end
        end
      end

      # Writes a page (and the title, when given). Everything is checked
      # (place, state, page, text, title, material) before anything is
      # used up or changed. Writing on a signed document makes a new
      # revision: the signatures it had stay in its history with the
      # content they signed, void for the new text, which is unsigned
      # until signed again.
      MAX_REVISIONS = 20

      def write_doc(c, item, page, text, title: nil)
        m = check_writing!(c, item, page)
        w = writable(item)
        body = text.to_s.strip.empty? ? "" : clean_body(text, max: w["page_length"])
        new_title = title ? clean_subject(title) : doc_of(item)["title"]
        pages = pages_of(item)
        pages[page - 1] = body
        changes = { "pages" => pages, "authors" => (Array(doc_of(item)["authors"]) | [c.name]).last(20), "title" => new_title }
        changes.merge!(revision_changes(item, new_title || doc_title(item), pages))
        use_material(c, m)
        set_doc(item, changes)
        @stats[:documents] += 1
        publish(:document_written, character: c, item: item, page: page)
        item
      end

      # The revision fields for new content: unchanged when nothing was
      # signed or the content is the same; else the old signatures go to the
      # history and the revision number moves on.
      def revision_changes(item, title, pages)
        d = doc_of(item)
        sigs = Array(d["signatures"])
        return {} if sigs.empty? || content_digest(title, pages) == doc_digest(item)

        old = { "rev" => d["rev"].to_i, "digest" => doc_digest(item), "signatures" => sigs, "until" => now.round }
        { "rev" => d["rev"].to_i + 1, "signatures" => nil, "history" => (Array(d["history"]) + [old]).last(MAX_REVISIONS) }
      end

      def sign_doc(c, item)
        w = doc!(item)
        # what can't be picked up (a charter on a lectern) is signed where it lies
        raise ValidationError, "You need to be holding #{item.name} to sign it." unless carried?(c, item) || (at_hand?(c, item) && item.flag?("no_take"))
        raise ValidationError, "#{item.name.capitalize} isn't something you sign." unless w["signable"]
        raise ValidationError, "#{item.name.capitalize} is sealed." if sealed?(item)
        raise ValidationError, "There is nothing written to sign." unless written?(item)

        sigs = Array(doc_of(item)["signatures"])
        dg = doc_digest(item)
        raise ValidationError, "You have signed it already." if sigs.any? { |s| s["id"] == c.id && signature_valid?(s, dg) }

        sigs = sigs.reject { |s| s["id"] == c.id } # a void signature of yours is replaced
        raise ValidationError, "There is no room for another signature." if sigs.size >= 50

        set_doc(item, "signatures" => sigs + [{ "name" => c.name, "id" => c.id, "t" => now.round, "digest" => doc_digest(item) }])
        publish(:document_signed, character: c, item: item)
        item
      end

      def seal_doc(c, item)
        w = doc!(item)
        raise ValidationError, "You need to be holding #{item.name} to seal it." unless carried?(c, item)
        raise ValidationError, "#{item.name.capitalize} can't be sealed." unless w["sealable"]
        raise ValidationError, "It is sealed already." if sealed?(item)

        set_doc(item, "seal" => { "by" => c.name, "id" => c.id, "t" => now.round })
        publish(:document_sealed, character: c, item: item)
        item
      end

      # Breaking a seal: anyone holding the item can, and it shows.
      def unseal_doc(c, item)
        doc!(item)
        raise ValidationError, "You need to be holding #{item.name}." unless carried?(c, item)
        raise ValidationError, "It isn't sealed." unless sealed?(item)

        set_doc(item, "seal" => doc_of(item)["seal"].merge("broken" => true, "broken_by" => c.name, "bt" => now.round))
        publish(:document_unsealed, character: c, item: item)
        item
      end

      # Copying what one item says onto another (blank, carried, writable):
      # the writing and title, never signatures or seals.
      def copy_doc(c, from, to)
        src = doc!(from)
        raise ValidationError, "You can't see that." unless at_hand?(c, from)
        raise ValidationError, "#{from.name.capitalize} can't be copied." unless src["copyable"]
        raise ValidationError, "#{from.name.capitalize} is sealed." if sealed?(from)
        raise ValidationError, "There is nothing written to copy." unless written?(from)
        raise ValidationError, "Copy it onto what?" if from.equal?(to)

        dest = doc!(to)
        raise ValidationError, "You need to be holding #{to.name}." unless carried?(c, to)
        raise ValidationError, "#{to.name.capitalize} can't be written on." if dest["readonly"] || sealed?(to)
        raise ValidationError, "#{to.name.capitalize} isn't blank." if written?(to)

        pages = pages_of(from).map(&:to_s)
        pages.pop while pages.size > 1 && pages.last.strip.empty?
        raise ValidationError, "#{to.name.capitalize} hasn't enough pages (#{dest['pages']})." if pages.size > dest["pages"].to_i
        if pages.any? { |p| p.length > dest["page_length"].to_i }
          raise ValidationError, "#{to.name.capitalize} hasn't room for that."
        end

        m = material!(c, (policy("documents") || {})["copy_material"] || dest["material"])
        title = doc_title(from)
        use_material(c, m)
        # a fresh document: nothing of the blank's past (signatures, history)
        set_doc(to, "pages" => pages, "title" => title, "copy_of" => title, "authors" => [c.name],
                    "signatures" => nil, "history" => nil, "rev" => nil, "seal" => nil)
        publish(:document_copied, character: c, from: from, item: to)
        to
      end
    end
  end
end
