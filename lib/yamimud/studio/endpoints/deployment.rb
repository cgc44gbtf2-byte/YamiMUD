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
          ["GET", "/api/deployment/operations", :deployment_operations],
          ["GET", "/api/deployment/operation", :deployment_operation],
          ["POST", "/api/deployment/operation/cancel", :deployment_operation_cancel, true],
          ["POST", "/api/deployment/reset_attempts", :deployment_reset_attempts, true],
          ["POST", "/api/deployment/check", :deployment_check, true],
          ["POST", "/api/deployment/fetch", :deployment_fetch, true],
          ["GET", "/api/deployment/local", :deployment_local],
          ["POST", "/api/deployment/import", :deployment_import, true],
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

        # GitHub, downloads, extraction, hashing and tests run in
        # background workers: these return the operation; poll
        # /api/deployment/operation?id= for progress and the result.
        def deployment_versions(ctx, p)
          ctx.require!("admin")
          { "operation" => deployment_sys.versions_async(limit: int(p, "limit", 20), by: "Studio:#{ctx.account&.name}") }
        end

        def deployment_changes(ctx, p)
          ctx.require!("admin")
          { "operation" => deployment_sys.changes_async(ref: p["ref"], by: "Studio:#{ctx.account&.name}") }
        end

        def deployment_operations(ctx, p)
          ctx.require!("admin")
          { "operations" => deployment_sys.operations.list(limit: int(p, "limit", 10)) }
        end

        def deployment_operation(ctx, p)
          ctx.require!("admin")
          deployment_sys.operation(p["id"].to_s) or raise NotFound, "no operation #{p['id']}"
        end

        def deployment_operation_cancel(ctx, p)
          ctx.require!("admin")
          { "cancelled" => deployment_sys.cancel_operation(p["id"].to_s, by: "Studio:#{ctx.account&.name}") }
        end

        def deployment_reset_attempts(ctx, _p)
          ctx.require!("admin")
          deployment_sys.reset_attempts!
          Log.audit("DEPLOYMENT attempts reset by Studio:#{ctx.account&.name}")
          { "ok" => true }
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
          { "operation" => deployment_sys.check_async(by: "Studio:#{ctx.account&.name}", ref: p["ref"]) }
        end

        def deployment_fetch(ctx, p)
          ctx.require!("admin")
          { "operation" => deployment_sys.fetch_async(ref: p["ref"], by: "Studio:#{ctx.account&.name}",
                                                      expected_sha256: p["expected_sha256"], local_source: p["local_source"]) }
        end

        # releases on the server's own machine
        def deployment_local(ctx, _p)
          ctx.require!("admin")
          { "directories" => deployment_sys.local_source_dirs, "releases" => deployment_sys.local_releases }
        end

        def deployment_import(ctx, p)
          ctx.require!("admin")
          { "operation" => deployment_sys.import_async(p["source"].to_s, by: "Studio:#{ctx.account&.name}", as: p["release_id"],
                                                       expected_sha256: p["expected_sha256"]) }
        end

        def deployment_validate(ctx, p)
          ctx.require!("admin")
          run_tests = p.key?("run_tests") ? (p["run_tests"] == true || p["run_tests"].to_s == "true") : nil
          { "operation" => deployment_sys.validate_async(release_id: p["release_id"], by: "Studio:#{ctx.account&.name}",
                                                         run_tests: run_tests, skip_reason: p["test_exception"]) }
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
            approve_migration: approve,
            approval: p["approval"],
            approve_expansion: p["approve_expansion"] == true || p["approve_expansion"].to_s == "true"
          )
        end

        def deployment_cancel(ctx, _p)
          ctx.require!("admin")
          { "cancelled" => deployment_sys.cancel(by: "Studio:#{ctx.account&.name}") }
        end

        def deployment_apply(ctx, p)
          ctx.require!("admin")
          approve = p["approve_migration"] == true || p["approve_migration"].to_s == "true"
          deployment_sys.apply(by: "Studio:#{ctx.account&.name}", release_id: p["release_id"], hotboot: false,
                               approve_migration: approve, approval: p["approval"],
                               approve_content_pins: p["approve_content_pins"] == true || p["approve_content_pins"].to_s == "true",
                               approve_expansion: p["approve_expansion"] == true || p["approve_expansion"].to_s == "true")
        end

        def deployment_hotboot(ctx, p)
          ctx.require!("admin")
          approve = p["approve_migration"] == true || p["approve_migration"].to_s == "true"
          deployment_sys.hotboot(by: "Studio:#{ctx.account&.name}", release_id: p["release_id"], approve_migration: approve,
                                 approval: p["approval"],
                                 approve_content_pins: p["approve_content_pins"] == true || p["approve_content_pins"].to_s == "true")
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
