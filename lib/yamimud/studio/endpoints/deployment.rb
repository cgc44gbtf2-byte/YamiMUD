# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # Updates & Deployment Studio workspace.
      #
      # All actions are restricted to administrators (capability "admin") and
      # delegate to the exact same `YamiMUD::Deployment::System` service used
      # by the in-game `update` commands. Credentials are never exposed.
      module Deployment
        ROUTES = [
          ["GET", "/api/deployment/status", :deployment_status],
          ["GET", "/api/deployment/versions", :deployment_versions],
          ["GET", "/api/deployment/changes", :deployment_changes],
          ["GET", "/api/deployment/diff", :deployment_diff],
          ["GET", "/api/deployment/history", :deployment_history],
          ["GET", "/api/deployment/logs", :deployment_logs],
          ["GET", "/api/deployment/config", :deployment_config],
          ["POST", "/api/deployment/check", :deployment_check, true],
          ["POST", "/api/deployment/fetch", :deployment_fetch, true],
          ["POST", "/api/deployment/validate", :deployment_validate, true],
          ["POST", "/api/deployment/schedule", :deployment_schedule, true],
          ["POST", "/api/deployment/cancel", :deployment_cancel, true],
          ["POST", "/api/deployment/apply", :deployment_apply, true],
          ["POST", "/api/deployment/hotboot", :deployment_hotboot, true],
          ["POST", "/api/deployment/rollback", :deployment_rollback, true]
        ].freeze

        def deployment_sys = @engine.deployment

        def deployment_status(ctx, _p)
          ctx.require!("admin")
          deployment_sys.status
        end

        def deployment_versions(ctx, p)
          ctx.require!("admin")
          { "versions" => deployment_sys.versions(limit: int(p, "limit", 20)) }
        end

        def deployment_changes(ctx, p)
          ctx.require!("admin")
          deployment_sys.changes(ref: p["ref"])
        end

        def deployment_diff(ctx, p)
          ctx.require!("admin")
          deployment_sys.diff(release_id: p["release_id"])
        end

        def deployment_history(ctx, p)
          ctx.require!("admin")
          { "history" => deployment_sys.history(limit: int(p, "limit", 20)) }
        end

        def deployment_logs(ctx, p)
          ctx.require!("admin")
          { "logs" => deployment_sys.logs(deployment_id: p["id"], limit: int(p, "limit", 100)) }
        end

        def deployment_config(ctx, _p)
          ctx.require!("admin")
          { "config" => deployment_sys.config_view }
        end

        def deployment_check(ctx, p)
          ctx.require!("admin")
          deployment_sys.check(by: "Studio:#{ctx.account&.name}", ref: p["ref"])
        end

        def deployment_fetch(ctx, p)
          ctx.require!("admin")
          deployment_sys.fetch(
            ref: p["ref"],
            by: "Studio:#{ctx.account&.name}",
            expected_sha256: p["expected_sha256"]
          ).except("diff")
        end

        def deployment_validate(ctx, p)
          ctx.require!("admin")
          run_tests = p.key?("run_tests") ? (p["run_tests"] == true || p["run_tests"].to_s == "true") : nil
          deployment_sys.validate(
            release_id: p["release_id"],
            by: "Studio:#{ctx.account&.name}",
            run_tests: run_tests
          )
        end

        def deployment_schedule(ctx, p)
          ctx.require!("admin")
          delay = int(p, "delay", 60)
          approve = p["approve_migration"] == true || p["approve_migration"].to_s == "true"
          hotboot = p.key?("hotboot") ? (p["hotboot"] == true || p["hotboot"].to_s == "true") : true
          deployment_sys.schedule(
            delay_seconds: delay,
            by: "Studio:#{ctx.account&.name}",
            release_id: p["release_id"],
            hotboot: hotboot,
            approve_migration: approve
          )
        end

        def deployment_cancel(ctx, _p)
          ctx.require!("admin")
          { "cancelled" => deployment_sys.cancel(by: "Studio:#{ctx.account&.name}") }
        end

        def deployment_apply(ctx, p)
          ctx.require!("admin")
          approve = p["approve_migration"] == true || p["approve_migration"].to_s == "true"
          deployment_sys.apply(
            by: "Studio:#{ctx.account&.name}",
            release_id: p["release_id"],
            hotboot: false,
            approve_migration: approve
          )
        end

        def deployment_hotboot(ctx, p)
          ctx.require!("admin")
          approve = p["approve_migration"] == true || p["approve_migration"].to_s == "true"
          deployment_sys.hotboot(
            by: "Studio:#{ctx.account&.name}",
            release_id: p["release_id"],
            approve_migration: approve
          )
        end

        def deployment_rollback(ctx, p)
          ctx.require!("admin")
          hotboot = p["hotboot"] == true || p["hotboot"].to_s == "true"
          confirm = p["confirm_data_loss"] == true || p["confirm_data_loss"].to_s == "true"
          deployment_sys.rollback(
            target_release_id: p["release_id"],
            by: "Studio:#{ctx.account&.name}",
            hotboot: hotboot,
            confirm_data_loss: confirm
          )
        end
      end
    end
  end
end
