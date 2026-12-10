# frozen_string_literal: true

module YamiMUD
  # Persists player characters (with inventories) to players/<name>.json.
  class PlayerStore
    DIR = "players"

    def initialize(store:)
      @store = store
    end

    FORMAT = 2

    def self.path_for(name) = "#{DIR}/#{name.to_s.downcase}.json"
    def self.document(char, seq) = char.to_h.merge("format" => FORMAT, "snapshot" => seq)

    def path(name) = PlayerStore.path_for(name)

    # Every saved character's name.
    def names = @store.list(DIR).map { |p| File.basename(p, ".json") }

    def exists?(name) = Character.valid_name?(name) && @store.exist?(path(name))

    def load(name)
      return nil unless Character.valid_name?(name)

      h = @store.read_json(path(name))
      return nil unless h
      raise StorageError, "#{name}: file format #{h['format']} is newer than this engine" if h["format"].to_i > FORMAT

      char = Character.from_h(h)
      seq = h["snapshot"].to_i
      char.persist_seq = seq
      char.contents.each { |c| stamp(c, seq) }
      char
    end

    def write(char, tx, seq: 0) = tx.write_json(path(char.name), PlayerStore.document(char, seq))

    private

    def stamp(entity, seq)
      entity.persist_seq = seq
      entity.contents.each { |c| stamp(c, seq) } if entity.respond_to?(:contents)
    end
  end
end
