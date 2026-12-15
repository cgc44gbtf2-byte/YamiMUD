# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio's Notes and Boards tab in the real front end (studio.js in
# the harness): definitions with placements, the live preview, boards and
# moderation for admins.
class TestNotesStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit notes], "start_room" => "sanctum:hall", "strict_content" => true },
                                 "studio" => { "enabled" => true, "port" => 0 } }, {})
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def http(method, path, body = nil)
    net = Net::HTTP.new("127.0.0.1", @engine.studio.port)
    net.read_timeout = 60
    req = method == :get ? Net::HTTP::Get.new(path) : Net::HTTP::Post.new(path)
    req["Cookie"] = @cookie if @cookie
    if method == :post
      req["Content-Type"] = "application/json"
      req["X-CSRF-Token"] = @csrf.to_s
      req.body = JSON.generate(body || {})
    end
    res = net.request(req)
    data = JSON.parse(res.body) rescue res.body # rubocop:disable Style/RescueModifier
    if path == "/api/login" && res.code == "200"
      @cookie = res["set-cookie"].split(";").first
      @csrf = data["csrf"]
    end
    [res.code.to_i, data]
  end

  def ok(r)
    raise "#{r[0]}: #{r[1]}" unless r[0].between?(200, 299)

    r[1]
  end

  def login(name)
    @cookie = @csrf = nil
    ok(http(:post, "/api/login", { "account" => name, "password" => "secret123" }))
  end

  def front(steps)
    skip "Node.js is not installed" unless NODE
    env = { "STUDIO_BASE" => "http://127.0.0.1:#{@engine.studio.port}", "STUDIO_COOKIE" => @cookie.to_s, "STUDIO_CSRF" => @csrf.to_s }
    out, err, st = Open3.capture3(env, NODE, File.join(YamiMUD::ROOT, "test/studio_harness.js"), JSON.generate(steps),
                                  File.join(YamiMUD::ROOT, "public/studio/studio.js"))
    raise "harness failed: #{err}" unless st.success?

    r = JSON.parse(out)
    assert_empty r["errors"], "front-end errors"
    r
  end

  def step(r, name) = r["steps"].find { |x| x["name"] == name }

  def test_notes_tab_in_the_real_front_end
    start_engine(@root, config) do |e|
      e.accounts.create("Ada", "secret123", role: "admin")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
    on_loop { @engine.notes.post_system("general", subject: "Welcome aboard", body: "hello") }
    login("Ada")
    r = front([
                { "name" => "defs", "wait" => 800, "code" => "S.notesView = 'definitions'; await viewNotes();" },
                { "name" => "boards", "wait" => 800, "code" => "S.notesView = 'boards'; await viewNotes();" },
                { "name" => "mod", "wait" => 800, "code" => "S.notesView = 'moderation'; await viewNotes();" },
                { "name" => "preview", "wait" => 800, "code" => "S.notesView = 'preview'; await viewNotes();" }
              ])
    d = step(r, "defs")["view"]
    assert_includes d, "Town notice board"
    assert_includes d, "in notes:scriptorium", "where the physical board stands"
    assert_includes d, "boards (4)"
    b = step(r, "boards")["view"]
    assert_includes b, "General"
    assert_includes step(r, "mod")["view"], "Moderation log"
    assert_includes step(r, "preview")["view"], "never anyone's real notes"
  end
end
