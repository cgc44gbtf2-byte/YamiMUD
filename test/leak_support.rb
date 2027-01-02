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
  # (1.3.0) the hourly numbers of `sysdiag history`: 48 of them, and the
  # rounds are not two days long (held in test_diagnostics_reports.rb).
  BOUNDED = [/\Aengine\.@metrics\./, /\Aengine\.@combat\.@archive/, /\Aengine\.@combat\.@rewarded\z/,
             /\Aengine\.@appearance\.@light_memo/, /\Aengine\.@diagnostics\.@history/].freeze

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
  # Every way from the engine's own parts (and the NPCs' fighting state) to
  # an object that should be gone: ["engine.@rpg.@sent{key}", ...].
  def who_holds(root, *targets, max_nodes: 1_500_000)
    want = {}.compare_by_identity
    targets.each { |t| want[t] = true }
    out = []
    seen = {}.compare_by_identity
    queue = [[root, "engine"]]
    i = 0
    while i < queue.size && i < max_nodes
      obj, path = queue[i]
      queue[i] = nil
      i += 1
      if want.key?(obj)
        out << path
        next
      end
      next if seen[obj]

      seen[obj] = true
      add = ->(v, step) { queue << [v, "#{path}#{step}"] if v.is_a?(Proc) || !leaf?(v) }
      case obj
      when Hash
        obj.each do |k, v|
          add.(v, "[#{k.is_a?(Symbol) || k.is_a?(String) ? k.to_s[0, 30] : k.class.name.split('::').last}]")
          add.(k, "{key}")
        end
      when Array, Set then obj.each { |v| add.(v, "[]") }
      when Proc
        b = obj.binding
        b.local_variables.each { |n| add.(b.local_variable_get(n), "(#{obj.source_location&.join(':').to_s.split('/').last} #{n})") }
      when Struct then obj.each_pair { |n, v| add.(v, ".#{n}") }
      end
      obj.instance_variables.each { |iv| add.(obj.instance_variable_get(iv), ".#{iv}") } unless obj.is_a?(Module) || obj.is_a?(Thread)
    end
    out.uniq
  end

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
