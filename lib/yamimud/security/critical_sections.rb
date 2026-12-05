# frozen_string_literal: true

module YamiMUD
  module Security
    # Engine operations that content code can trigger. Each runs with
    # ScriptTimeout deferred, so a watchdog interruption is delivered only
    # after the operation completed (see Guard). Listed in one place so the
    # protected surface is easy to review.
    CRITICAL = {
      "YamiMUD::Entity" => %i[move_to],
      "YamiMUD::World" => %i[transfer spawn destroy move_actor place_character extract_character register unregister
                             write_snapshot remark_dirty reset_area create_area create_room create_prototype link unlink
                             add_reset],
      "YamiMUD::Store" => %i[commit submit transaction transaction_async],
      "YamiMUD::Connection" => %i[write raw_write transmit flush close],
      "YamiMUD::Session" => %i[write push_handler pop_handler replace_handler],
      "YamiMUD::Scheduler" => %i[after every cancel_owner run_due],
      "YamiMUD::EventBus" => %i[subscribe unsubscribe unsubscribe_owner],
      "YamiMUD::Commands::Registry" => %i[register unregister_owner],
      "YamiMUD::Content::Loader" => %i[reload unload load_pack],
      "YamiMUD::Writer" => %i[enqueue]
    }.freeze

    def self.protect!
      CRITICAL.each do |class_name, methods|
        klass = Object.const_get(class_name)
        mod = Module.new do
          # `...` forwards without allocating argument arrays/hashes.
          methods.each { |m| module_eval("def #{m}(...) = Guard.critical { super(...) }", __FILE__, __LINE__) }
        end
        klass.prepend(mod)
      end
    end
  end
end

YamiMUD::Security.protect!
