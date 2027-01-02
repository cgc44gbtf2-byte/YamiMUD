# frozen_string_literal: true

module YamiMUD
  class World
    # Areas that an earlier version saved (mixed into World after Persistence,
    # docs/MAPPING.md#upgrading-from-113). The format of saved areas is the
    # same; the attributes that came with 1.1.4 and 1.1.5 are in them twice,
    # once where 1.1.3 keeps them (Attributes::COPY).
    module EarlierSaves
      def load_area(h, source = "area")
        return super unless h.is_a?(Hash)

        doc = Attributes.settled(h)
        area = super(doc, source)
        area.props = Attributes.bare(area.props) # (read by now: builders and packs never see the copy)
        area.mark_unsaved! if half?(doc, "env_map") || Array(doc["rooms"]).any? { |rh| half?(rh, "map") }
        area
      end

      private

      # Saved by 1.1.4, without the copy, or by 1.1.3, with nothing else: the
      # next save writes both.
      def half?(doc, newer) = Attributes.uncopied?(doc, newer) || Attributes.outdated?(doc, newer)
    end
  end
end
