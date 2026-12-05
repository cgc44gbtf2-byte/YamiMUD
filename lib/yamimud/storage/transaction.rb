# frozen_string_literal: true

module YamiMUD
  class Store
    # Collects operations; nothing touches disk until the block returns.
    class Transaction
      attr_reader :ops

      def initialize(store)
        @store = store
        @ops = []
      end

      def write_json(rel, obj)
        @store.resolve(rel)
        @ops << { "op" => "write", "path" => rel, "data" => @store.encode(obj) }
        self
      end

      def write_text(rel, text)
        @store.resolve(rel)
        @ops << { "op" => "write", "path" => rel, "data" => text.to_s }
        self
      end

      def delete(rel)
        @store.resolve(rel)
        @ops << { "op" => "delete", "path" => rel }
        self
      end
    end
  end
end
