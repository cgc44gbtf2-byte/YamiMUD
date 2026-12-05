# frozen_string_literal: true

require_relative "../test_helper"

# The reactor's two optimisations: the epoll selector (Linux) and the
# Activity index that lets each loop phase visit only busy connections.
class TestReactor < Minitest::Test
  def setup
    @sel = YamiMUD::Selector.create("auto")
    skip "epoll not available" unless @sel
    @open = []
  end

  def teardown
    @open&.each { |io| io.close unless io.closed? }
    @sel&.close
  end

  def pair
    a, b = UNIXSocket.pair
    @open.push(a, b)
    [a, b]
  end

  def test_reports_readable_like_io_select
    a, b = pair
    c, d = pair
    @sel.add(a)
    @sel.add(c)
    assert_nil @sel.select([], [], 0)
    b.write("x")
    readable, writable = @sel.select([], [], 0)
    assert_equal [a], readable
    assert_empty writable
    d.write("y")
    readable, = @sel.select([], [], 0)
    assert_equal [a, c].sort_by(&:fileno), readable.sort_by(&:fileno)
  end

  def test_writers_and_extra_readers_are_per_call
    a, b = pair
    _, writable = @sel.select([], [a], 0)
    assert_equal [a], writable
    assert_nil @sel.select([], [], 0), "write interest dropped once no longer requested"
    b.write("z")
    readable, = @sel.select([a], [], 0)
    assert_equal [a], readable
    assert_nil @sel.select([], [], 0), "extra reader dropped once no longer passed"
  end

  # Descriptor numbers are reused after close. Removing before closing and
  # ownership checks keep a new socket from inheriting (or losing) the old
  # registration.
  def test_descriptor_reuse
    a, b = pair
    @sel.add(a)
    fd = a.fileno
    @sel.remove(a)
    a.close
    b.close
    c, d = pair
    c, d = d, c if d.fileno == fd # watch whichever end reused the old number
    @sel.add(c)
    @sel.remove(a) # stale remove for the old socket must not affect the new one
    d.write("hello")
    readable, = @sel.select([], [], 0)
    assert_equal [c], readable
  end

  def test_hangup_is_reported_as_readable
    a, b = pair
    @sel.add(a)
    b.close
    readable, = @sel.select([], [], 0)
    assert_equal [a], readable
    assert_equal "", a.read_nonblock(10, exception: false).to_s
  end
end

class TestActivityIndex < Minitest::Test
  def test_idle_connections_are_not_visited
    server = YamiMUD::Server.new(on_connect: ->(c) { c.write("hi\n") }, on_disconnect: ->(_) {},
                                 host: "127.0.0.1", port: 0, max_connections: 100, max_per_host: 100).start
    clients = Array.new(40) { TCPSocket.new("127.0.0.1", server.port) }
    5.times do
      server.poll(0.05)
      server.flush_all
    end
    assert_equal 40, server.connections.size
    assert_empty server.activity.output_connections, "all output sent; nothing left to visit"
    refute server.activity.input?

    clients[7].write("look\r\n")
    3.times { server.poll(0.05) }
    busy = server.activity.input_connections
    assert_equal 1, busy.size
    assert_equal "look", busy.first.next_line

    clients[3].close
    3.times { server.poll(0.05) }
    assert_equal 39, server.connections.size
  ensure
    clients&.each { |c| c.close unless c.closed? }
    server&.stop
  end
end
