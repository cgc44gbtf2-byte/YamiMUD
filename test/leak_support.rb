# frozen_string_literal: true

require "weakref"

# The leak checks shared by test/unit/test_leaks.rb and the economy's leak
# test: see test_leaks.rb for what they check. The including test defines
# `settle` (time passes, everything is saved).
module LeakSupport
  # Collections that are bounded by design, whatever the rounds do:
  # metric reservoirs (fixed size), the combat log archive (combat_log
  # "retained"), the rewarded-defeats guard (10,000 ids).
  # (0.27.1) appearance's light memo: one entry per room seen, capped at
  # 10,000 and emptied whenever the hour or the weather changes, so its size
  # between rounds depends on when the game clock last ticked (seen once:
  # 0 -> 8 rooms, the memo emptied just before the first measurement).
  BOUNDED = [/\Aengine\.@metrics\./, /\Aengine\.@combat\.@archive/, /\Aengine\.@combat\.@rewarded\z/,
             /\Aengine\.@appearance\.@light_memo/].freeze

  WARMUP = 4
  ROUNDS = (ENV["LEAK_ROUNDS"] || 12).to_i

  # -- the checks ---------------------------------------------------------------------------

  # Sizes of every collection reachable from `root`, by a path that is the
  # same in every snapshot (ivar names; hash keys only when they are short
  # symbols or strings, else "[*]", whose sizes are summed).
  def collection_sizes(root, max_nodes: 400_000)
    sizes = Hash.new(0)
    seen = {}.compare_by_identity
    queue = [[root, "engine"]]
    i = 0
    while i < queue.size && i < max_nodes
      obj, path = queue[i]
      i += 1
      next if seen[obj]

      seen[obj] = true
      case obj
      when Hash
        sizes[path] += obj.size
        obj.each do |k, v|
          label = (k.is_a?(Symbol) || (k.is_a?(String) && k.size <= 24 && k.match?(/\A[a-z_]+\z/))) ? k.to_s : "*"
          queue << [v, "#{path}[#{label}]"] unless leaf?(v)
          queue << [k, "#{path}{key}"] unless leaf?(k)
        end
        next
      when Array
        sizes[path] += obj.size
        obj.each { |v| queue << [v, "#{path}[]"] unless leaf?(v) }
        next
      when Set
        sizes[path] += obj.size
        next
      when YamiMUD::Entity
        next # world data: rooms, items, characters (checked by the collected check)
      end
      next if leaf?(obj)

      obj.instance_variables.each do |iv|
        v = obj.instance_variable_get(iv)
        queue << [v, "#{path}.#{iv}"] unless leaf?(v)
      end
    end
    sizes
  end

  def leaf?(v)
    v.nil? || v.is_a?(String) || v.is_a?(Symbol) || v.is_a?(Numeric) || v == true || v == false ||
      v.is_a?(Module) || v.is_a?(Proc) || v.is_a?(Method) || v.is_a?(IO) || v.is_a?(Thread) || v.is_a?(Mutex) ||
      v.is_a?(Queue) || v.is_a?(Time)
  end

  # Runs the scenario; `round` returns the objects the round created and
  # removed again (they must be collected).
  def check_leaks(name, ignore: [], &round)
    WARMUP.times { |i| Thread.new { round.call(i) }.join }
    refs = []
    run = lambda do |from|
      ROUNDS.times { |i| refs.concat(Thread.new { Array(round.call(from + i)).map { |o| WeakRef.new(o) } }.value) }
      settle
      GC.start(full_mark: true, immediate_sweep: true)
      collection_sizes(@engine)
    end
    a = run.call(WARMUP)
    b = run.call(WARMUP + ROUNDS)
    5.times { GC.start(full_mark: true, immediate_sweep: true) }

    grown = b.filter_map do |path, n|
      next if (BOUNDED + ignore).any? { |re| path.match?(re) }

      d = n - a[path]
      "#{path}: #{a[path]} -> #{n}" if d >= ROUNDS / 2
    end
    alive = refs.count(&:weakref_alive?)
    assert_empty grown, "#{name}: collections growing with every round"
    assert_operator refs.size, :>=, ROUNDS, "#{name}: the scenario creates something to check" unless refs.empty?
    assert_operator alive, :<=, [6, refs.size / 10].max,
                    "#{name}: #{alive} of #{refs.size} objects removed during the rounds are still alive"
  end

end
