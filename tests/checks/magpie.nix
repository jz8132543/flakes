{
  config,
  lib,
  fra0Pkgs,
  ...
}:
{
  magpie-gateway-test =
    let
      cfg = config.flake.nixosConfigurations.fra0.config;
      gateway = cfg.services.magpie;
      service = cfg.systemd.services.magpie;
      routing = cfg.systemd.services.magpie-model-routing;
      watch = cfg.systemd.paths.magpie-model-routing;
      contextDefaults = cfg.systemd.services.magpie-context-defaults;
      contextDefaultsSource = builtins.readFile ../../nixos/modules/services/ai/gateway/magpie.nix;
      gatewayKey = cfg.systemd.services.magpie-gateway-key;
      containers = cfg.virtualisation.oci-containers.containers;
      proxy = cfg.services.traefik.proxies.magpie;
    in
    assert lib.assertMsg
      (
        gateway.enable
        && gateway.domain == "api.dora.im"
        && gateway.passwordSecretKey == "password"
        && gateway.defaultModelContextWindow == 1048576
        && gateway.providersWithoutUpstreamStreaming == [ "api-casa-gpt" ]
        && !(containers ? magpie)
        && !(containers ? metapi)
        && !(cfg.ports ? metapi)
        && !(cfg.systemd.services ? podman-magpie)
        && !(cfg.systemd.services ? podman-metapi)
        && service.serviceConfig.User == "magpie"
        && service.serviceConfig.StandardOutput == "null"
        && service.environment.MAGPIE_PUBLIC_URL == "https://${gateway.domain}"
        && service.environment.MAGPIE_WEB_URL == "https://${gateway.domain}"
        && service.environment.MAGPIE_ADDR == "127.0.0.1:3425"
        && builtins.elem fra0Pkgs.opencode service.path
        && service.environment.OPENCODE_CONFIG_DIR == "${gateway.dataDir}/opencode"
        && routing.environment.OPENCODE_CONFIG_DIR == service.environment.OPENCODE_CONFIG_DIR
        && builtins.elem "magpie.service" routing.wantedBy
        && builtins.elem "magpie.service" watch.wantedBy
        && builtins.elem "${gateway.dataDir}/magpie/providers.json" watch.pathConfig.PathChanged
        && builtins.elem "${gateway.dataDir}/cache/magpie/models" watch.pathConfig.PathChanged
        && lib.hasPrefix "password:" service.serviceConfig.LoadCredential
        && contextDefaults.serviceConfig.Type == "oneshot"
        && builtins.elem "magpie.service" contextDefaults.after
        && builtins.elem "magpie.service" contextDefaults.partOf
        && lib.hasInfix "cfg.defaultModelContextWindow" contextDefaultsSource
        && lib.hasInfix "--reasoning-override none,low,medium,high,xhigh,max" contextDefaultsSource
        && lib.hasInfix "provider set \"$provider\" stream=off" contextDefaultsSource
        && lib.hasInfix "provider retry-in-place \"$provider\" yes" contextDefaultsSource
        && lib.hasInfix "errors=magpie patience=4m" contextDefaultsSource
        && lib.hasInfix "provider rest-cap \"$provider\" off" contextDefaultsSource
        && lib.hasInfix "provider}/*" contextDefaultsSource
        && proxy.rule == "Host(`${gateway.domain}`)"
        && proxy.target == "http://${gateway.web.bind}:${toString gateway.web.port}"
        && builtins.elem "https://${gateway.domain}/manifest.json" cfg.services.cluster-monitoring.server.publicEndpoints
        && builtins.elem "https://metapi.dora.im/" cfg.services.cluster-monitoring.server.publicEndpoints
        && builtins.elem gateway.dataDir cfg.environment.global-persistence.directories
        && builtins.elem gateway.dataDir cfg.services.restic.backups.borgbase.paths
        && builtins.elem "${gateway.dataDir}/cache/**" cfg.services.restic.backups.borgbase.exclude
        && cfg.services.restic.backups.koofr.paths == [ gateway.dataDir ]
        && cfg.services.restic.backups.koofr.timerConfig.OnCalendar == "daily"
        && cfg.services.restic.backups.koofr.timerConfig.Persistent
        && cfg.services.restic.backups.koofr.repository == "rclone:koofr-webdav:restic/fra0"
        && builtins.elem "magpie.service" gatewayKey.after
        && builtins.elem "magpie.service" gatewayKey.partOf
        && lib.hasPrefix "openai_api_key:" gatewayKey.serviceConfig.LoadCredential
        && gatewayKey.serviceConfig.StandardOutput == "null"
      )
      "Magpie must serve api.dora.im natively via magpie-cli with doubled SOPS password, loopback binding, and persistent data";
    fra0Pkgs.runCommand "magpie-gateway-test"
      {
        startScript = service.serviceConfig.ExecStart;
        keyScript = gatewayKey.serviceConfig.ExecStart;
        contextScript = fra0Pkgs.writeShellScript "magpie-context-test" contextDefaults.script;
      }
      ''
        test -x "$startScript"
        grep -q -- '--web=127.0.0.1:${toString gateway.web.port}' "$startScript"

        # Verify start script doubles SOPS password (>=16 chars), rejects empty/short/invalid-charset values without echoing secrets.
        workdir="$(mktemp -d)"
        mkdir -p "$workdir/creds" "$workdir/bin"
        cat > "$workdir/bin/mock-magpie" <<'EOF'
        #!/bin/sh
        if [ "$1" = "lan" ]; then exit 0; fi
        printf 'MAGPIE_WEB_KEY=%s\n' "$MAGPIE_WEB_KEY" > "$MOCK_OUT"
        EOF
        chmod +x "$workdir/bin/mock-magpie"

        sed "s|${lib.getExe gateway.package}|$workdir/bin/mock-magpie|g" "$startScript" > "$workdir/start.sh"
        chmod +x "$workdir/start.sh"

        export CREDENTIALS_DIRECTORY="$workdir/creds"
        export MOCK_OUT="$workdir/out"

        : > "$CREDENTIALS_DIRECTORY/password"
        if "$workdir/start.sh" 2>"$workdir/err"; then exit 1; fi
        grep -q "is empty" "$workdir/err"

        printf 'short7\n' > "$CREDENTIALS_DIRECTORY/password"
        if "$workdir/start.sh" 2>"$workdir/err"; then exit 1; fi
        grep -q "at least 16 characters" "$workdir/err"
        ! grep -q "short7" "$workdir/err"

        printf 'bad!char!123\n' > "$CREDENTIALS_DIRECTORY/password"
        if "$workdir/start.sh" 2>"$workdir/err"; then exit 1; fi
        grep -q "at least 16 characters" "$workdir/err"
        ! grep -q "bad!char" "$workdir/err"

        printf 'pass1234\r\n' > "$CREDENTIALS_DIRECTORY/password"
        "$workdir/start.sh"
        test "$(cat "$MOCK_OUT")" = "MAGPIE_WEB_KEY=pass1234pass1234"

        # Gateway key reconciliation from SOPS openai_api_key.
        cat > "$workdir/bin/key-magpie" <<'EOF'
        #!/bin/sh
        f="$MAGPIE_CALLER_KEYS"
        [ -f "$f" ] || echo '[]' > "$f"
        secret="$(cat)"
        echo "$1 $2" >> "$MOCK_LOG"
        case "$2" in
          add) ${fra0Pkgs.jq}/bin/jq --arg n "$3" --arg s "$secret" '. + [{id: "id1", name: $n, secret: $s}]' "$f" > "$f.new" ;;
          rotate) ${fra0Pkgs.jq}/bin/jq --arg i "$3" --arg s "$secret" 'map(if .id == $i then .secret = $s else . end)' "$f" > "$f.new" ;;
        esac
        mv "$f.new" "$f"
        EOF
        chmod +x "$workdir/bin/key-magpie"
        export MAGPIE_BIN="$workdir/bin/key-magpie" MAGPIE_CALLER_KEYS="$workdir/caller-keys.json" MOCK_LOG="$workdir/calls"
        : > "$MOCK_LOG"

        printf 'sk-first-secret-value\nignored\n' > "$CREDENTIALS_DIRECTORY/openai_api_key"
        "$keyScript"
        test "$(wc -l < "$MOCK_LOG")" = 1
        grep -q '^gateway-key add' "$MOCK_LOG"
        "$keyScript"
        test "$(wc -l < "$MOCK_LOG")" = 1

        printf 'sk-second-secret-value\n' > "$CREDENTIALS_DIRECTORY/openai_api_key"
        "$keyScript"
        test "$(wc -l < "$MOCK_LOG")" = 2
        test "$(${fra0Pkgs.jq}/bin/jq -r '.[0].secret' "$MAGPIE_CALLER_KEYS")" = sk-second-secret-value
        test "$(${fra0Pkgs.jq}/bin/jq length "$MAGPIE_CALLER_KEYS")" = 1

        printf 'short\n' > "$CREDENTIALS_DIRECTORY/openai_api_key"
        if "$keyScript" 2> "$workdir/err"; then exit 1; fi
        ! grep -q short "$workdir/err"

        # Routing IDs are not providers: processing auto/* used to abort this unit.
        cat > "$workdir/bin/context-magpie" <<'EOF'
        #!/bin/sh
        printf '%s\n' "$*" >> "$MOCK_LOG"
        case "$*" in
          *auto/*|*group/*) exit 1 ;;
          *'/*'*--reasoning-override*) exit 1 ;;
        esac
        EOF
        cat > "$workdir/bin/curl" <<'EOF'
        #!/bin/sh
        printf '%s\n' '{"data":[{"id":"auto/test"},{"id":"group/test"},{"id":"omni/test"},{"id":"omni/second"},{"id":null}]}'
        EOF
        chmod +x "$workdir/bin/context-magpie" "$workdir/bin/curl"
        contextProgram=$(sed -n 's|^\(/nix/store/.*\)/bin/magpie-default-model-context$|\1/bin/magpie-default-model-context|p' "$contextScript")
        sed -e 's|^export PATH=.*|export PATH=${
          fra0Pkgs.lib.makeBinPath [
            fra0Pkgs.coreutils
            fra0Pkgs.jq
          ]
        }:"$PATH"|' \
          -e 's|${lib.getExe gateway.package}|context-magpie|g' \
          "$contextProgram" > "$workdir/context.sh"
        : > "$MOCK_LOG"
        PATH="$workdir/bin:$PATH" ${fra0Pkgs.bash}/bin/bash "$workdir/context.sh"
        test "$(wc -l < "$MOCK_LOG")" = 6
        grep -Fx 'provider set api-casa-gpt stream=off errors=magpie patience=4m' "$MOCK_LOG"
        grep -Fx 'provider retry-in-place api-casa-gpt yes' "$MOCK_LOG"
        grep -Fx 'provider rest-cap api-casa-gpt off' "$MOCK_LOG"
        grep -Fx 'model spec omni/* --context 1048576' "$MOCK_LOG"
        touch "$out"
      '';

  magpie-transport-test =
    fra0Pkgs.runCommand "magpie-transport-test"
      {
        nativeBuildInputs = [ fra0Pkgs.python3 ];
      }
      ''
        python -B ${../magpie-transport-test.py} \
          ${lib.getExe config.flake.nixosConfigurations.fra0.config.services.magpie.package} \
          ${config.flake.nixosConfigurations.fra0.config.systemd.services.magpie-model-routing.serviceConfig.ExecStart} \
          ${lib.getExe fra0Pkgs.opencode}
        touch "$out"
      '';
}
