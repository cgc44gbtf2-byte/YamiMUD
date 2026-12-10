# frozen_string_literal: true

module YamiMUD
  module Economy
    # Investigations for staff ('ledger anomalies | duplicates | reconcile').
    # Read-only: corrections go through the transaction engine ('ledger
    # correct', 'ledger issue|remove'), which records and audits them.
    module Audit
      module_function

      # Unusual transactions in the last `hours`: amounts above `threshold`
      # (default: 100x the median movement), money created or destroyed by
      # staff, frozen-account corrections, and pairs of accounts passing
      # money back and forth many times (possible laundering or a bot).
      def anomalies(eco, hours: 24, threshold: 0)
        since = eco.wall_now - (hours * 3600)
        list = eco.ledger.recent(5000).select { |t| t["at"].to_f >= since }
        moved = list.map { |t| t["legs"].select { |_, _, d| d.positive? }.sum { |_, _, d| d } }.sort
        median = moved.empty? ? 0 : moved[moved.size / 2]
        limit = threshold.positive? ? threshold : [median * 100, 1].max
        out = []
        list.each do |t|
          amount = t["legs"].select { |_, _, d| d.positive? }.sum { |_, _, d| d }
          cur = t["legs"].first&.[](1)
          out << "#{t['id']} #{t['type']}: #{eco.fmt(cur, amount)} by #{t['by'] || '?'} (large)" if amount >= limit && cur
          src = t.dig("meta", "source").to_s
          sink = t.dig("meta", "sink").to_s
          out << "#{t['id']} #{t['type']}: staff #{src.empty? ? sink : src} #{eco.fmt(cur, amount)} by #{t['by']}" if cur && (%w[admin].include?(src) || %w[admin].include?(sink))
          out << "#{t['id']} correction by #{t['by']}" if t["type"] == "correction"
        end
        pairs = Hash.new(0)
        list.each do |t|
          next unless t["type"] == "transfer"

          ids = (t["legs"].map(&:first) + Array(t["parties"])).select { |i| i.start_with?("w:") }.uniq.sort
          pairs[ids] += 1 if ids.size == 2
        end
        pairs.each { |ids, n| out << "#{ids.join(' <-> ')}: #{n} transfers in #{hours}h" if n >= 20 }
        out.uniq
      end

      # Every item id that exists twice: the world (escrow and stockrooms
      # included) and the saved files of players who are away.
      def duplicates(eco)
        seen = Hash.new { |h, k| h[k] = [] }
        eco.world.each_entity { |e| seen[e.id] << "world:#{e.location&.id || '-'}" if e.is_a?(Item) }
        online = eco.world.players.map { |p| p.name.downcase }
        eco.engine.players.names.each do |name|
          next if online.include?(name.downcase)

          doc = eco.engine.store.read_json(PlayerStore.path_for(name)) or next
          walk = lambda do |list|
            Array(list).each do |h|
              next unless h.is_a?(Hash)

              seen[h["id"]] << "player:#{name}" if h["id"].is_a?(String) && h["proto_id"]
              walk.(h["contents"])
            end
          end
          walk.(doc["character"]&.[]("contents") || doc["contents"])
        end
        out = seen.select { |_, l| l.size > 1 }.map { |id, l| "#{id}: #{l.join(', ')}" }
        eco.vault.records.each_key { |id| out << "#{id}: in the escrow records but not in the world" unless eco.world.find(id) }
        out
      end

      # Everything at once: the ledger's invariants, coins against cash,
      # escrow against its purposes, duplicated items.
      def reconcile(eco)
        problems = eco.ledger.audit + eco.coin_audit + eco.orphaned_holds + duplicates(eco)
        cur = eco.ledger.currencies_in_use
        summary = "#{eco.ledger.accounts.size} accounts, #{cur.size} currencies, " +
                  cur.map { |c| s = eco.ledger.supply(c); "#{c}: #{eco.fmt(c, s['circulating'])} circulating (#{eco.fmt(c, s['reserved'])} reserved)" }.join("; ")
        { problems: problems.uniq, summary: summary }
      end
    end
  end
end
