# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # What `sysdiag` and `netdiag` show (docs/DIAGNOSTICS.md). Administrators only.
      module Diagnostics
        ROUTES = [
          ["GET", "/api/diagnostics", :diagnostics], ["POST", "/api/diagnostics/snapshot", :diagnostics_snapshot],
          ["GET", "/api/diagnostics/compare", :diagnostics_compare], ["GET", "/api/diagnostics/connections", :diagnostics_connections],
          ["POST", "/api/diagnostics/leaks", :diagnostics_leaks]
        ].freeze

        def diag!(ctx)
          raise PermissionDenied, "diagnostics need admin" unless ctx.can?("admin")

          @engine.diagnostics
        end

        def diagnostics(ctx, _p)
          d = diag!(ctx)
          d.overview.merge("snapshots" => d.snapshots.map { |k, s| { "name" => k, "at" => s["at"] } }, "tables" => d.largest_tables(12), "history" => d.history.last(48))
        end

        def diagnostics_snapshot(ctx, p) = { "name" => diag!(ctx).take_snapshot(p["name"]) }
        def diagnostics_compare(ctx, p) = diag!(ctx).compare(str(p, "from"), p["to"].to_s.empty? ? nil : p["to"])

        def diagnostics_connections(ctx, p)
          d = diag!(ctx)
          page(p, d.connections.sort_by(&:id).map { |s| d.connection_report(s) })
        end

        # It holds the game up for a moment: asked for by a button, never by
        # the page itself, and at most once a minute (the system refuses).
        def diagnostics_leaks(ctx, _p)
          d = diag!(ctx)
          Log.audit("DIAG LEAKS by #{ctx.account.name} (studio)")
          d.leak_scan
        end
      end
    end
  end
end
