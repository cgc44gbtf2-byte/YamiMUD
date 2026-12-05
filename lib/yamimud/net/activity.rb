# frozen_string_literal: true

module YamiMUD
  # Index of connections that need attention this loop iteration, so the
  # loop's phases touch only those instead of scanning every connection:
  #
  #   input   a complete line is queued (Connection#finish_line)
  #   output  bytes were queued or released (Connection#transmit, barriers)
  #   closed  the connection closed (Connection#close)
  #
  # With thousands of mostly idle players, the scans this replaces were the
  # largest per-iteration cost. Loop-thread only (no locking).
  class Activity
    EMPTY = [].freeze

    # Called with a connection just before its socket is closed.
    attr_accessor :on_closing

    def initialize
      @input = {}.compare_by_identity
      @output = {}.compare_by_identity
      @closed = {}.compare_by_identity
    end

    def input!(conn) = (@input[conn] = true)
    def output!(conn) = (@output[conn] = true)
    def closed!(conn) = (@closed[conn] = true)
    def closing!(conn) = @on_closing&.call(conn)

    def input? = !@input.empty?
    def input_connections = @input.keys
    def output_connections = @output.keys

    # Returns the marked connections and clears the mark; callers re-mark
    # any they could not finish.
    def take_input = take(@input)
    def take_output = take(@output)
    def take_closed = take(@closed)

    def forget(conn)
      @input.delete(conn)
      @output.delete(conn)
      @closed.delete(conn)
    end

    private

    def take(set)
      return EMPTY if set.empty?

      keys = set.keys
      set.clear
      keys
    end
  end
end
