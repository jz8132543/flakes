{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  cfg = config.services.pi-web;
in
{
  options.services.pi-web = {
    enable = lib.mkEnableOption "Pi Web local coding agent interface";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.pi-web;
      description = "The Pi Web package to run.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = osConfig.ports.pi-web;
      description = "The loopback port used by Pi Web.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];

    systemd.user.services.pi-web = {
      Unit = {
        Description = "Pi Web local coding agent interface";
        After = [ "network.target" ];
      };

      Service = {
        ExecStart = pkgs.writeShellScript "pi-web-start" ''
          set -euo pipefail
          runtimeDir="${config.home.homeDirectory}/.local/state/pi-web/${cfg.package.version}"
          appDir="${cfg.package}/lib/pi-web"

          mkdir -p "$runtimeDir"
          rm -rf "$runtimeDir/bin.new"
          cp -R --no-preserve=mode,ownership "$appDir/bin" "$runtimeDir/bin.new"
          chmod -R u+rwX "$runtimeDir/bin.new"
          rm -rf "$runtimeDir/bin"
          mv "$runtimeDir/bin.new" "$runtimeDir/bin"
          ln -sfn "$appDir/node_modules" "$runtimeDir/node_modules"
          ln -sfn "$appDir/package.json" "$runtimeDir/package.json"
          ln -sfn "$appDir/next.config.ts" "$runtimeDir/next.config.ts"
          ln -sfn "$appDir/public" "$runtimeDir/public"
          rm -rf "$runtimeDir/.next"
          cp -R --no-preserve=mode,ownership "$appDir/.next" "$runtimeDir/.next"
          chmod -R u+rwX "$runtimeDir/.next"

          exec ${pkgs.nodejs_24}/bin/node "$runtimeDir/bin/pi-web.js" \
            --port ${toString cfg.port} --hostname 127.0.0.1 --no-open
        '';
        Restart = "on-failure";
        RestartSec = "5s";
      };

      Install.WantedBy = [ "default.target" ];
    };

    systemd.user.services.pi-web-model-catalog = {
      Unit = {
        Description = "Refresh Pi Web models from api.dora.im";
        After = [ "pi-web.service" ];
        Requires = [ "pi-web.service" ];
        StartLimitIntervalSec = "1h";
        StartLimitBurst = 3;
      };

      Service = {
        Type = "oneshot";
        Restart = "on-failure";
        RestartSec = "5min";
        ExecStart = pkgs.writeShellScript "pi-web-model-catalog-refresh" ''
          set -euo pipefail
          started=$(${pkgs.coreutils}/bin/date +%s%3N)
          ${pkgs.curl}/bin/curl --disable --noproxy 127.0.0.1 \
            --fail --silent --show-error --max-time 30 \
            --retry 3 --retry-connrefused --retry-max-time 10 \
            --json '{"provider":"gateway"}' \
            'http://127.0.0.1:${toString cfg.port}/api/models/refresh' |
            ${pkgs.jq}/bin/jq -e '.completed == true' >/dev/null

          # Pi Web also reports completed=true for a provider skipped without credentials.
          ${pkgs.jq}/bin/jq -er --argjson started "$started" '
            .gateway | if (.checkedAt // 0) >= $started and (.models | length) > 0
            then "Refreshed \(.models | length) gateway models"
            else error("Pi did not save a fresh gateway catalog") end
          ' "$HOME/.pi/agent/models-store.json"
        '';
      };
    };

    systemd.user.timers.pi-web-model-catalog = {
      Unit.Description = "Periodically refresh Pi Web models from api.dora.im";
      Timer = {
        OnStartupSec = "2min";
        OnUnitActiveSec = "12h";
        Unit = "pi-web-model-catalog.service";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
