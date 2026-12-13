# frozen_string_literal: true

module YamiMUD
  # Rewards given at most once per character and operation (1.0.0): a
  # quest kill credited for a defeat, reputation or a pack's own reward
  # from a party. The operations done are kept on the character (a short
  # list, saved with it), so a repeat (a re-published event, a retry, a
  # second system crediting the same thing) is refused, across restarts
  # too. Callers choose operation names unique to what they give: the
  # combat system's defeats carry its per-boot prefix.
  module RewardLedger
    PROP = "reward_ops"
    MAX = 200

    module_function

    def token(op) = "r#{Digest::SHA256.hexdigest(op.to_s)[0, 16]}"
    def done?(entity, op) = Array(entity[PROP]).include?(token(op))

    # Runs the block unless `op` was done for `entity`; records it when the
    # block returns without raising. Returns whether it ran. A nil op
    # always runs (no once-only guarantee asked for).
    def once(entity, op)
      return (yield; true) if op.nil? || !entity.respond_to?(:[]=)
      return false if done?(entity, op)

      yield
      list = Array(entity[PROP]) + [token(op)]
      list = list.last(MAX)
      entity[PROP] = list
      true
    end
  end
end
