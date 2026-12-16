# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The body of a background deployment worker (bin/yamimud-deploy-worker
    # OP_FILE). It reads the operation, runs it through a Pipeline, and
    # writes progress and the result back into the same file. It has no
    # engine: no world, no sockets, no player data in memory. The GitHub
    # token, when the operation needs one, arrives on stdin, never in the
    # environment or the operation file.
    module WorkerMain
      module_function

      # The same work in a thread, with an injected client (tests only).
      def run_inline(op_path, client, cancel)
        run(op_path, client: client, cancel: cancel, inline: true)
      end

      def run(op_path, client: nil, cancel: nil, inline: false)
        doc = JSON.parse(File.read(op_path))
        write = lambda do |changes|
          doc = doc.merge(changes)
          doc["updated_at"] = Time.now.utc.iso8601
          AtomicFile.write(op_path, JSON.generate(doc))
        end
        secrets = inline ? {} : JSON.parse($stdin.read.to_s.then { |s| s.empty? ? "{}" : s })
        token = secrets["token"]
        config = Config.new(doc["config"], root: doc["root"], path: doc["config_path"])
        layout = Layout.new(config)
        stop = false
        unless inline
          %w[TERM INT].each do |sig|
            Signal.trap(sig) do
              stop = true
              Sandbox.kill_children!
              exit!(143)
            end
          end
        end
        progress = lambda do |msg|
          doc["progress"] = (Array(doc["progress"]) + [{ "at" => Time.now.utc.iso8601, "message" => ConfigHelpers.redact_text(msg.to_s, [token]) }]).last(50)
          write.({})
        end
        write.("state" => "running", "pid" => Process.pid, "started_at" => Time.now.utc.iso8601)
        client ||= GitHubClient.new(config, layout: layout, token: token)
        pipe = Pipeline.new(config, layout: layout, client: client, progress: progress, cancel: cancel || -> { stop })
        p = doc["params"] || {}
        result = case doc["kind"]
                 when "check" then pipe.check(ref: p["ref"], current_commit: p["current_commit"])
                 when "versions"
                   rel = client.list_releases(limit: p["limit"] || 20)
                   { "versions" => rel.empty? ? client.list_tags(limit: p["limit"] || 20) : rel }
                 when "changes" then pipe.changes(ref: p["ref"], current_commit: p["current_commit"])
                 when "fetch"
                   pipe.fetch(ref: p["ref"], by: doc["by"], expected_sha256: p["expected_sha256"], local_source: p["local_source"],
                              tls: p["tls"] || {}).except("manifest", "diff")
                 when "validate"
                   pipe.validate(release_id: p["release_id"], by: doc["by"], run_tests: p["run_tests"], skip_reason: p["skip_reason"])
                       .tap { |r| r["tests"]&.delete("output") }
                 else raise ValidationError, "unknown operation #{doc['kind']}"
                 end
        write.("state" => "done", "result" => result, "finished_at" => Time.now.utc.iso8601)
        0
      rescue StandardError, ScriptError => e
        msg = ConfigHelpers.redact_text("#{e.message}", [token])
        begin
          write&.call("state" => "failed", "error" => msg, "error_class" => e.class.name, "finished_at" => Time.now.utc.iso8601)
        rescue StandardError
          nil
        end
        1
      end
    end
  end
end
