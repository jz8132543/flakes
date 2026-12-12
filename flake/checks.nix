{
  config,
  self,
  inputs,
  lib,
  wineAudioHome,
  ...
}:
let
  getHostToplevel =
    name: cfg:
    let
      inherit (cfg.pkgs.stdenv.hostPlatform) system;
    in
    {
      "${system}"."nixos/${name}" = cfg.config.system.build.toplevel;
    };
  hostToplevels = lib.foldr lib.recursiveUpdate { } (
    lib.mapAttrsToList getHostToplevel config.flake.nixosConfigurations
  );
  fra0Pkgs = config.flake.nixosConfigurations.fra0.pkgs;
  koofrTest = {
    "x86_64-linux"."koofr-test" = import ../tests/koofr-test.nix {
      inherit inputs;
      configurations = config.flake.nixosConfigurations;
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
    };
  };
  rustdeskClusterTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."rustdesk-cluster-test" =
      import ../tests/rustdesk-cluster-test.nix
        {
          pkgs = fra0Pkgs;
          configurations = config.flake.nixosConfigurations;
        };
  };
  livekitSuiteTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."livekit-suite-test" =
      let
        lazy = import ../nixos/modules/services/livekit-suite/test-discovery.nix { inherit lib; };
        cfg = config.flake.nixosConfigurations.fra0.config.services.livekitSuite;
        hostConfigs = map (name: config.flake.nixosConfigurations.${name}.config) [
          "fra0"
          "cu"
          "sjc0"
        ];
        hosts = map (host: host.services.livekitSuite) hostConfigs;
      in
      assert lazy.noPackages && lazy.colmena;
      assert cfg.topology.primary.name == "fra0";
      assert builtins.length cfg.topology.sfuNodes == 3;
      assert builtins.length cfg.topology.turnServers == 9;
      assert builtins.length cfg.topology.redisNodes == 1;
      assert lib.all (host: host.sfu.enable && host.turn.enable && !host.development) hosts;
      assert lib.all (
        host:
        let
          secret = host.sops.secrets."livekit/master_secret";
        in
        secret.sopsFile == host.sops-file.get "common.yaml"
        && secret.key == "livekit/master_secret"
        && !secret.terraformOutput.enable
        && host.services.livekitSuite.secretFile == secret.path
      ) hostConfigs;
      fra0Pkgs.runCommand "livekit-suite-test"
        {
          nativeBuildInputs = with fra0Pkgs; [
            python3
            nodejs
            livekit
            coturn
            redis
            (python3.withPackages (ps: [
              ps.cryptography
              ps.websockets
            ]))
          ];
        }
        ''
            cp -r ${../nixos/modules/services/livekit-suite} suite
            chmod -R u+w suite
            python3 -B suite/test-runtime.py -v
            python3 -B suite/test-android-control.py -v
            node --check suite/frontend/app.js
          python3 -B suite/test-services.py
          touch "$out"
        '';
  };
  desktopEvaluationTest = {
    "x86_64-linux"."desktop-evaluation-test" =
      let
        results = lib.genAttrs [ "arx8" "surface" ] (
          name:
          lib.genAttrs [ "umbriel" "gnome" ] (
            session:
            let
              host = config.flake.nixosConfigurations.${name}.extendModules {
                modules = [ { desktop.defaultSession = lib.mkForce session; } ];
              };
            in
            {
              # Force complete module evaluation, without building either system.
              system = builtins.unsafeDiscardStringContext host.config.system.build.toplevel.drvPath;
              home = builtins.unsafeDiscardStringContext host.config.home-manager.users.tippy.home.activationPackage.drvPath;
            }
          )
        );
      in
      fra0Pkgs.runCommand "desktop-evaluation-test" { result = builtins.toJSON results; } ''
        printf '%s\n' "$result" > "$out"
      '';
  };
  wineAudioLaunchersTest = {
    "x86_64-linux"."wine-audio-launchers-test" = import ../tests/wine-audio-launchers-test.nix {
      inherit (wineAudioHome) pkgs;
      home = wineAudioHome.config;
      bitwigPackage = config.flake.packages.x86_64-linux.bitwig-studio-patched;
    };
  };
  fluxdownConfigTest = {
    "x86_64-linux"."fluxdown-config-test" = import ../tests/fluxdown-config-test.nix {
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
      configurations = config.flake.nixosConfigurations;
    };
  };
  homepageConfigTest = {
    "x86_64-linux"."homepage-config-test" = import ../tests/homepage-config-test.nix {
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
      configurations = config.flake.nixosConfigurations;
    };
  };
  bitwigPackageTest = {
    "x86_64-linux"."bitwig-package-test" = import ../tests/bitwig-package-test.nix {
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
      package = config.flake.packages.x86_64-linux.bitwig-studio-patched;
      hostPackages = config.flake.nixosConfigurations.arx8.config.environment.systemPackages;
    };
  };
  arx8KernelTest."x86_64-linux"."arx8-kernel-test" =
    let
      host = config.flake.nixosConfigurations.arx8;
      kernel = host.config.boot.kernelPackages.kernel;
      upstream = inputs.nix-cachyos-kernel.packages.x86_64-linux.linux-cachyos-bore-lto-zen4;
    in
    assert lib.assertMsg (
      kernel.drvPath == upstream.drvPath
    ) "arx8 must use the cacheable upstream BORE LTO Zen 4 kernel";
    assert host.config.hardware.nvidia.open;
    host.pkgs.runCommand "arx8-kernel-test"
      {
        nativeBuildInputs = [ host.pkgs.kmod ];
        moduleTree = host.config.system.modulesTree;
        release = kernel.modDirVersion;
      }
      ''
        for module in nvidia nvidia_drm nvidia_modeset nvidia_uvm legion_laptop brutal v4l2loopback; do
          vermagic=$(modinfo -b "$moduleTree" -k "$release" -F vermagic "$module")
          test "''${vermagic%% *}" = "$release"
        done
        test "$(modinfo -b "$moduleTree" -k "$release" -F license nvidia)" = "Dual MIT/GPL"
        touch "$out"
      '';
  gpuStorageConfigTest = {
    "x86_64-linux"."gpu-storage-config-test" =
      fra0Pkgs.runCommand "gpu-storage-config-test"
        {
          result = builtins.toJSON (
            import ../tests/gpu-storage-config-test.nix {
              inherit lib;
              configurations = config.flake.nixosConfigurations;
            }
          );
        }
        ''
          printf '%s\n' "$result" > "$out"
        '';
  };
  waydroidConfigTest = {
    "x86_64-linux"."waydroid-config-test" = import ../tests/waydroid-config-test.nix {
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
      configurations = config.flake.nixosConfigurations;
    };
  };
  umbrielNoctaliaTest = {
    "x86_64-linux"."umbriel-noctalia-test" =
      fra0Pkgs.runCommand "umbriel-noctalia-test"
        {
          result = builtins.toJSON (
            import ../tests/umbriel-noctalia-test.nix {
              inherit lib;
              configurations = config.flake.nixosConfigurations;
            }
          );
        }
        ''
          set -o pipefail
          mkdir -p "$out"
          printf '%s\n' "$result" > "$out/checks.json"
          ${fra0Pkgs.luajit}/bin/luajit ${../tests/noctalia-sysmon-cards-test.lua} \
            ${../home-manager/modules/desktop/noctalia/sysmon-cards/card.luau}
          ${lib.concatMapStringsSep "\n"
            (
              name:
              let
                home = config.flake.nixosConfigurations.${name}.config.home-manager.users.tippy;
              in
              ''
                # Config-only CLI: never launch a graphical compositor in the sandbox.
                ${home.programs.umbriel.package}/bin/umbriel config validate \
                  -c ${home.xdg.configFile."umbriel/config.toml".source} --json \
                  | tee "$out/${name}-umbriel.json"
                # Realize the upstream HM checkConfig derivation as well.
                test -s ${home.xdg.configFile."noctalia/config.toml".source}
                # The CLI accepts unknown keys with warnings; the preset must be warning-free.
                ${home.programs.noctalia.package}/bin/noctalia config validate \
                  ${home.xdg.configFile."noctalia/config.toml".source} 2>&1 \
                  | tee "$out/${name}-noctalia.txt"
                if grep -E '(^|[[:space:]])WARN[[:space:]]' "$out/${name}-noctalia.txt"; then
                  exit 1
                fi
                # Building the override catches read-only upstream .desktop modes.
                grep -Fx 'NotShowIn=Umbriel;umbriel;' \
                  ${home.xdg.configFile."autostart/org.fcitx.Fcitx5.desktop".source}
              ''
            )
            [
              "arx8"
              "surface"
            ]
          }
        '';
  };
  wallpaperHdrTest = {
    "x86_64-linux"."wallpaper-hdr-test" =
      let
        pkgs = config.flake.nixosConfigurations.arx8.pkgs;
      in
      pkgs.runCommand "wallpaper-hdr-test"
        {
          nativeBuildInputs = [
            (pkgs.python3.withPackages (p: [
              p.numpy
              p.pillow
            ]))
          ];
        }
        ''
          python3 -B ${../tests/wallpaper-hdr-test.py} ${../pkgs/wallpaper/hdr.py} \
            ${pkgs.wallpaper.hdr}/wallpaper-hdr.png \
            ${pkgs.wallpaper.showcase}/wallpaper.png \
            ${pkgs.wallpaper.showcaseHdr}/wallpaper-hdr.png \
            ${pkgs.wallpaper.showcaseLockscreen}/lockscreen.png
          touch "$out"
        '';
  };
  mihomoSubscriptionTest = {
    "x86_64-linux"."mihomo-subscription-test" =
      let
        host = config.flake.nixosConfigurations.arx8;
        source = lib.fileset.toSource {
          root = ../.;
          fileset = lib.fileset.unions [
            ../tests/test-mihomo-subscription.py
            ../nixos/modules/desktop/mihomo-subscription.sh
          ];
        };
      in
      host.pkgs.runCommand "mihomo-subscription-test"
        {
          nativeBuildInputs = [
            (host.pkgs.python3.withPackages (ps: [ ps.pyyaml ]))
            host.pkgs.bash
            host.pkgs.coreutils
            host.pkgs.meow-rs
          ];
          updater = host.config.system.build.mihomoSubscriptionUpdater;
          PUBLISHED_MIHOMO_CONFIG =
            config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/mihomo.yaml".file;
          PUBLISHED_MIHOMO_SMART_CONFIG =
            config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/mihomo-smart.yaml".file;
          PUBLISHED_MEOW_CONFIG =
            config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/meow.yaml".file;
          PUBLISHED_VLESS_URIS =
            config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/v2ray.txt".file;
          PUBLISHED_HONK_URIS =
            config.flake.nixosConfigurations.fra0.config.sops.templates."subscription/honk.txt".file;
          PUBLISHED_HEALTH_CHECK_URL =
            config.flake.nixosConfigurations.fra0.config.services.subscriptionPublisher.healthCheckUrl;
          MIHOMO_REAL_BIN = lib.getExe host.config.services.mihomo.package;
          # The desktop host runs the fork kernel, so validate with that binary.
          MIHOMO_SMART_BIN = lib.getExe host.pkgs.nur.repos.zerozawa.mihomo-smart;
          MIHOMO_BIN = lib.getExe fra0Pkgs.mihomo;
          # The updater invokes the kernel by absolute path because the fork
          # ships mihomo-smart; a bare `mihomo` PATH lookup would fail.
          MIHOMO_UPDATER_SCRIPT = lib.getExe host.config.system.build.mihomoSubscriptionUpdater;
          # Geo databases are needed to validate the published document with the
          # real kernel binary; the updater service itself no longer touches them.
          MIHOMO_GEOIP = "${fra0Pkgs.v2ray-geoip}/share/v2ray/geoip.dat";
          MIHOMO_GEOSITE = "${fra0Pkgs.v2ray-domain-list-community}/share/v2ray/geosite.dat";
          MIHOMO_MMDB = fra0Pkgs.dbip-country-lite.mmdb;
          # Check the merged upstream sandbox, including the no-updater case.
          MIHOMO_DIRECTORY_CASES = builtins.unsafeDiscardStringContext (
            builtins.toJSON (
              map
                (
                  subscription:
                  let
                    cfg =
                      (host.extendModules {
                        modules = [ { services.mihomo.subscription.enable = lib.mkForce subscription; } ];
                      }).config;
                  in
                  {
                    inherit subscription;
                    service = cfg.systemd.services.mihomo.serviceConfig;
                    requires = cfg.systemd.services.mihomo.requires or [ ];
                    after = cfg.systemd.services.mihomo.after or [ ];
                    bootstrap =
                      if cfg.systemd.services ? mihomo-subscription-bootstrap then
                        { serviceConfig = cfg.systemd.services.mihomo-subscription-bootstrap.serviceConfig; }
                      else
                        null;
                    tmpfiles = cfg.systemd.tmpfiles.rules;
                    persistence = cfg.environment.global-persistence.directories;
                  }
                )
                [
                  true
                  false
                ]
            )
          );
        }
        ''
          test -x "$updater/bin/mihomo-subscription-update"
          python3 -B ${source}/tests/test-mihomo-subscription.py -v
          touch "$out"
        '';
  };
  proxyXhttpTest = {
    "x86_64-linux"."proxy-xhttp-test" = import ../tests/xray-config-test.nix {
      pkgs = fra0Pkgs;
    };
  };
  mihomoSmartGroupTest = {
    "x86_64-linux"."mihomo-smart-group-test" =
      let
        assertions = import ../tests/mihomo-smart-group-test.nix { inherit lib; };
        failures = lib.attrNames (lib.filterAttrs (_: v: v.expected != v.result) assertions);
      in
      fra0Pkgs.runCommand "mihomo-smart-group-test"
        {
          # runCommand 的 env 需要字符串；列表会让求值失败。
          failures = lib.concatStringsSep " " failures;
        }
        ''
          if [ -n "$failures" ]; then
            echo "mihomo-smart group assertions failed:" >&2
            for name in $failures; do echo "  - $name" >&2; done
            exit 1
          fi
          touch "$out"
        '';
  };
  speedtestWorkerTest = {
    "x86_64-linux"."speedtest-worker-test" =
      let
        source = lib.fileset.toSource {
          root = ../.;
          fileset = lib.fileset.unions [
            ../tests/speedtest-worker-test.mjs
            ../terraform/cloudflare.tf
            ../terraform/.terraform.lock.hcl
            ../terraform/modules/speedtest-worker
          ];
        };
      in
      fra0Pkgs.runCommand "speedtest-worker-test" { nativeBuildInputs = [ fra0Pkgs.nodejs ]; } ''
        node --test ${source}/tests/speedtest-worker-test.mjs
        touch "$out"
      '';
  };
  mactahoeMigrationTest = {
    "x86_64-linux"."mactahoe-migration-test" =
      fra0Pkgs.runCommand "mactahoe-migration-test"
        {
          nativeBuildInputs = [ fra0Pkgs.python3 ];
          MIGRATION_SOURCE = ../home-manager/modules/desktop/mactahoe/migration.py;
        }
        ''
          python3 -B ${../tests/mactahoe-migration-test.py} -v
          touch "$out"
        '';
  };
  mactahoeAppearanceTest = {
    "x86_64-linux"."mactahoe-appearance-test" =
      let
        pkgs = config.flake.nixosConfigurations.arx8.pkgs;
      in
      pkgs.runCommand "mactahoe-appearance-test"
        {
          nativeBuildInputs = [ pkgs.python3 ];
          APPEARANCE_SOURCE = ../home-manager/modules/desktop/mactahoe/appearance.py;
        }
        ''
          python3 -B ${../tests/mactahoe-appearance-test.py} -v
          touch "$out"
        '';
  };
  mactahoeFirefoxTest = {
    "x86_64-linux"."mactahoe-firefox-test" =
      fra0Pkgs.runCommand "mactahoe-firefox-test"
        {
          nativeBuildInputs = [ fra0Pkgs.python3 ];
          FIREFOX_SOURCE = ../home-manager/modules/desktop/mactahoe/firefox.py;
          FIREFOX_MODULE_SOURCE = ../home-manager/modules/desktop/mactahoe/firefox.nix;
        }
        ''
          python3 -B ${../tests/mactahoe-firefox-test.py} -v
          touch "$out"
        '';
  };
  mactahoeStartupAssetsTest = {
    "x86_64-linux"."mactahoe-startup-assets-test" =
      let
        host = config.flake.nixosConfigurations.arx8;
      in
      host.pkgs.runCommand "mactahoe-startup-assets-test"
        {
          nativeBuildInputs = [ host.pkgs.python3 ];
          STARTUP_SOURCE = ../nixos/modules/desktop/mactahoe/assets;
          STARTUP_PACKAGE = host.config.desktop.mactahoe.startupPackage;
          PLYMOUTH_PLUGIN = "${host.config.boot.plymouth.package}/lib/plymouth/script.so";
        }
        ''
          python3 -B ${../tests/mactahoe-startup-assets-test.py} -v
          touch "$out"
        '';
  };
  rimeStateTest = {
    "x86_64-linux" = lib.genAttrs [ "rime-state-test" "fcitx5-rime-state-test" ] (
      testName:
      let
        isFcitx = testName == "fcitx5-rime-state-test";
        cfg =
          (config.flake.nixosConfigurations.arx8.extendModules {
            modules = [
              { desktop.inputMethod.framework = lib.mkForce (if isFcitx then "fcitx5" else "ibus"); }
            ];
          }).config;
        home = cfg.home-manager.users.tippy;
      in
      fra0Pkgs.runCommand testName
        {
          nativeBuildInputs = [
            fra0Pkgs.python3
            fra0Pkgs.bash
            fra0Pkgs.stdenv.cc
          ];
          buildInputs = [ fra0Pkgs.librime ];
          RIME_DATA = cfg.system.build.rimeUserData;
          RIME_HOME = home.home.homeDirectory;
          RIME_INIT = home.home.activation.initializeRimeState.data;
          RIME_SUBDIR = if isFcitx then ".local/share/fcitx5/rime" else ".config/ibus/rime";
          FCITX_CONFIG = if isFcitx then home.xdg.configFile."fcitx5/config".source else "";
          FCITX_PROFILE = if isFcitx then home.xdg.configFile."fcitx5/profile".source else "";
          CHROMIUM_ARGS = if isFcitx then builtins.toJSON home.programs.chromium.commandLineArgs else "[]";
        }
        ''
          cc ${../tests/rime-smoke-test.c} -lrime -o rime-smoke-test
          export RIME_SMOKE="$PWD/rime-smoke-test"
          python3 -B ${../tests/rime-state-test.py} -v
          touch "$out"
        ''
    );
  };
  hostIndependenceTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."host-independence-test" =
      let
        result = import ../tests/ssh-host-independence-test.nix {
          inherit self lib;
          configurations = config.flake.nixosConfigurations;
        };
      in
      assert lib.assertMsg (
        result.sshArtifactsUnchanged && result.extensionControlUnchanged && result.systemToplevelsUnchanged
      ) "Adding a host inventory entry changed an existing system derivation.";
      fra0Pkgs.runCommand "host-independence-test" { result = builtins.toJSON result; } ''
        printf '%s\n' "$result" > "$out"
      '';
  };
  grafanaRuntimeHostsTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."grafana-runtime-hosts-test" =
      fra0Pkgs.runCommand "grafana-runtime-hosts-test"
        {
          nativeBuildInputs = [ fra0Pkgs.python3 ];
          dashboard =
            config.flake.nixosConfigurations.fra0.config.services.grafana.settings.dashboards.default_home_dashboard_path;
        }
        ''
          python3 -c 'import json,os; v=json.load(open(os.environ["dashboard"]))["templating"]["list"][0]; assert v["type"] == "query"; assert v["query"] == "label_values(up{job=\"node\"}, instance)"; assert v["options"] == []; assert v["refresh"] == 1; assert v["datasource"]["uid"] == "prometheus-default"'
          touch "$out"
        '';
  };
  aiAuthenticationTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."ai-authentication-test" =
      let
        cfg = config.flake.nixosConfigurations.fra0.config;
        containers = cfg.virtualisation.oci-containers.containers;
        newApiScript = cfg.systemd.services.new-api-bootstrap.script;
        mcpEnv = containers.contextforge.environment;
        realm = builtins.fromJSON cfg.sops.templates."keycloak-realm-dora".content;
        openhands = cfg.systemd.services.openhands-oauth2-proxy.serviceConfig.ExecStart;
        inherit (realm) clients;
        openhandsClient = lib.findFirst (client: client.clientId == "openhands") null clients;
        results = {
          newApi =
            lib.hasInfix ''upsert_opt "RegisterEnabled" "false"'' newApiScript
            && lib.hasInfix ''upsert_opt "PasswordRegisterEnabled" "false"'' newApiScript
            && lib.hasInfix ''upsert_opt "PasswordLoginEnabled" "true"'' newApiScript;
          contextforge =
            mcpEnv.PUBLIC_REGISTRATION_ENABLED == "false"
            && mcpEnv.SSO_AUTO_CREATE_USERS == "false"
            && mcpEnv.SSO_ENABLED == "true"
            && mcpEnv.SSO_PRESERVE_ADMIN_AUTH == "true"
            && mcpEnv.PLATFORM_ADMIN_EMAIL == "i@${cfg.networking.domain}";
          keycloakRealm = realm.realm == "users" && !realm.registrationAllowed;
          keycloakExistingRealm =
            lib.hasInfix "registration_allowed = false" cfg.systemd.services.keycloak-ldap-reconcile.script
            && builtins.elem "keycloak-ldap-reconcile.service" cfg.systemd.services.keycloak.requires;
          openhandsOidc =
            lib.hasInfix "openhands-oauth2-proxy-start" openhands
            && builtins.elem "podman-openhands.service" cfg.systemd.services.openhands-oauth2-proxy.after
            && openhandsClient != null
            && openhandsClient.standardFlowEnabled
            && !openhandsClient.directAccessGrantsEnabled;
          openhandsDedicatedSecrets =
            lib.any (lib.hasPrefix "gateway-key:") cfg.systemd.services.openhands-bootstrap.serviceConfig.LoadCredential
            && cfg.sops.secrets ? "openai_api_key"
            &&
              lib.hasInfix cfg.sops.placeholder."openhands/backend_api_key"
                cfg.sops.templates."openhands-gateway.env".content
            &&
              lib.hasInfix cfg.sops.placeholder."openhands/oidc-secret"
                cfg.sops.templates."openhands-oauth2-proxy.env".content;
          difyRemoved =
            !(containers ? dify-api)
            && !(cfg.ports ? dify-api)
            && !(cfg.systemd.services ? dify-bootstrap)
            && !(lib.any (client: client.clientId == "dify") clients);
          openhandsIsLoopbackOnly =
            lib.any (port: lib.hasInfix "127.0.0.1:3290:8000" port) containers.openhands.ports
            && lib.hasInfix "openhands-oauth2-proxy-start" openhands
            && cfg.systemd.services.openhands-oauth2-proxy.serviceConfig.DynamicUser;
          openhandsContainerRestricted =
            lib.elem "--security-opt=no-new-privileges" containers.openhands.extraOptions
            && lib.elem "--cap-drop=ALL" containers.openhands.extraOptions
            && lib.elem "--pids-limit=256" containers.openhands.extraOptions
            && containers.openhands.environment.AGENT_CANVAS_ALLOW_LAN_SESSION_KEY == "true"
            && !(lib.any (volume: lib.hasInfix "/run/docker.sock" volume) containers.openhands.volumes);
          openhandsEgressRestricted =
            cfg.services.ai.openhands.network.enable
            && lib.elem "--network=openhands" containers.openhands.extraOptions
            && lib.hasInfix "iifname \"openhands0\" ip saddr 10.231.48.0/28 ip daddr 10.231.48.1 tcp dport 3280" cfg.networking.firewall.extraInputRules
            && lib.hasInfix "169.254.0.0/16" cfg.networking.nftables.tables.openhands.content
            && lib.hasInfix "192.168.0.0/16" cfg.networking.nftables.tables.openhands.content
            && lib.hasInfix "oifname \"eth0\" tcp dport { 80, 443 } accept" cfg.networking.nftables.tables.openhands.content
            && lib.hasInfix "10.231.48.1:3280/v1" cfg.services.ai.openhands.gatewayBaseUrl;
          openhandsLegacyEntryRedirects =
            let
              http = cfg.services.traefik.dynamicConfigOptions.http;
              alias = http.routers.openhands-aliases;
            in
            alias.rule == "Host(`chat.dora.im`)"
            && alias.service == "noop@internal"
            && alias.middlewares == [ "openhands-canonical-domain" ]
            &&
              http.middlewares.openhands-canonical-domain.redirectRegex.replacement
              == "https://openhands.dora.im/$1"
            && openhandsClient.redirectUris == [ "https://openhands.dora.im/oauth2/callback" ];
        };
      in
      assert lib.assertMsg (lib.all (value: value) (
        builtins.attrValues results
      )) "fra0 AI authentication policy must disable registration and use Keycloak for OpenHands";
      fra0Pkgs.runCommand "ai-authentication-test" { result = builtins.toJSON results; } ''
        printf '%s\n' "$result" > "$out"
      '';
  };
  newApiResponsesPolicyTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."new-api-responses-policy-test" =
      let
        host = config.flake.nixosConfigurations.fra0;
        cfg = host.config;
        policy = cfg.services.new-api.chatCompletionsToResponses;
        variant =
          value:
          (host.extendModules {
            modules = [ { services.new-api.chatCompletionsToResponses = lib.mkForce value; } ];
          }).config;
        valid =
          value:
          lib.all (
            item: item.assertion || !(lib.hasPrefix "services.new-api.chatCompletionsToResponses:" item.message)
          ) (variant value).assertions;
        unmanaged = variant null;
        disabled = variant { enable = false; };
        defaults = variant { };
        custom = variant {
          enable = true;
          allChannels = false;
          channelIds = [ 17 ];
          channelTypes = [ 1 ];
          modelPatterns = policy.modelPatterns ++ [
            "^alias's[.]name\\\\path\"[$](suffix)?$"
            "^alias[\n\t]$"
          ];
        };
        invalidRegex = variant {
          enable = true;
          modelPatterns = [ "(?=unsupported-lookahead)" ];
        };
        fixture = conf: {
          policy = conf.services.new-api.chatCompletionsToResponses;
          # Only test the emitted text, not builds referenced by unrelated bootstrap steps.
          script = builtins.unsafeDiscardStringContext conf.systemd.services.new-api-bootstrap.script;
        };
        script = cfg.systemd.services.new-api-bootstrap.script;
      in
      assert cfg.services.new-api.enable && !(cfg.services.ai.litellm.enable or false);
      assert !(builtins.hasAttr "litellm" cfg.virtualisation.oci-containers.containers);
      assert cfg.services.new-api.domain == "metapi.dora.im";
      assert host.options.services.new-api.chatCompletionsToResponses.default == { };
      assert policy.enable && policy.allChannels;
      assert policy.channelIds == [ ] && policy.channelTypes == [ ];
      assert policy == defaults.services.new-api.chatCompletionsToResponses;
      assert builtins.length policy.modelPatterns == 4;
      assert valid null && valid { } && valid { enable = true; };
      assert valid {
        enable = true;
        allChannels = false;
        channelIds = [ 17 ];
      };
      assert valid {
        enable = true;
        allChannels = false;
        channelTypes = [ 1 ];
      };
      assert
        !(valid {
          enable = true;
          allChannels = false;
        });
      assert lib.all
        (
          patterns:
          !(valid {
            enable = true;
            modelPatterns = patterns;
          })
        )
        [
          [ ]
          [ "" ]
          [ " \t\r\n" ]
          [
            "^valid$"
            " "
          ]
        ];
      assert valid {
        enable = false;
        allChannels = false;
        modelPatterns = [ ];
      };
      assert lib.all (text: lib.hasInfix text script) [
        ''upsert_opt "RegisterEnabled" "false"''
        ''upsert_opt "PasswordRegisterEnabled" "false"''
        ''upsert_opt "PasswordLoginEnabled" "true"''
        "SYNC_FREQUENCY"
      ];
      assert !(lib.hasInfix "systemctl restart" script);
      fra0Pkgs.runCommand "new-api-responses-policy-test"
        {
          nativeBuildInputs = [
            fra0Pkgs.go
            cfg.services.postgresql.package
          ];
          fixtures = fra0Pkgs.writeText "new-api-responses-policy-fixtures.json" (
            builtins.toJSON (
              lib.mapAttrs (_: fixture) {
                fra0 = cfg;
                inherit
                  unmanaged
                  disabled
                  custom
                  invalidRegex
                  defaults
                  ;
              }
            )
          );
        }
        ''
          export HOME="$TMPDIR" GOCACHE="$TMPDIR/go-cache" GO111MODULE=off
          export PGHOST="$PWD" PGPORT=55432 PGDATABASE=new_api
          initdb -D pg --auth=trust --no-locale >/dev/null
          trap 'pg_ctl -D pg -m immediate -w stop >/dev/null' EXIT
          pg_ctl -D pg -o "-k $PWD -h \"\" -p $PGPORT" -w start >/dev/null
          createdb new_api
          go run ${../tests/new-api-responses-policy-test.go} "$fixtures"
          touch "$out"
        '';
  };
  workbuddyTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."workbuddy2api-hub-test" =
      let
        cfg = config.flake.nixosConfigurations.fra0.config;
        gateway = cfg.services.workbuddy2api-hub;
        container = cfg.virtualisation.oci-containers.containers.workbuddy2api-hub;
        proxy = cfg.services.traefik.proxies.workbuddy2api-hub;
        env = cfg.sops.templates."workbuddy2api-hub-env";
      in
      assert lib.assertMsg (
        gateway.enable
        && gateway.domain == "workbuddy.dora.im"
        && container.ports == [ "127.0.0.1:${toString gateway.port}:8788" ]
        && lib.hasInfix "--lan >/dev/null" (lib.concatStringsSep " " container.cmd)
        && container.environment.WB_MEDIA_DIR == "/app/usage/media"
        && container.environmentFiles == [ env.path ]
        && env.mode == "0600"
        && lib.hasInfix cfg.sops.placeholder.openai_api_key env.content
        && proxy.rule == "Host(`${gateway.domain}`)"
        && proxy.target == "http://127.0.0.1:${toString gateway.port}"
        && builtins.elem "https://${gateway.domain}/health" cfg.services.cluster-monitoring.server.publicEndpoints
        && builtins.elem gateway.dataDir cfg.environment.global-persistence.directories
        && builtins.elem gateway.dataDir cfg.services.restic.backups.borgbase.paths
      ) "WorkBuddy must use SOPS credentials, loopback-only publishing and persistent data";
      fra0Pkgs.runCommand "workbuddy2api-hub-test" { nativeBuildInputs = [ fra0Pkgs.python3 ]; } ''
        mkdir -p tests nixos/modules/services/ai/gateway
        cp ${../tests/test-workbuddy2api-hub.py} tests/test-workbuddy2api-hub.py
        cp ${../nixos/modules/services/ai/gateway/workbuddy2api-hub-init.py} nixos/modules/services/ai/gateway/workbuddy2api-hub-init.py
        python3 -B tests/test-workbuddy2api-hub.py -v
        touch "$out"
      '';
  };
  magpieTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."magpie-gateway-test" =
      let
        cfg = config.flake.nixosConfigurations.fra0.config;
        gateway = cfg.services.magpie;
        service = cfg.systemd.services.magpie;
        contextDefaults = cfg.systemd.services.magpie-context-defaults;
        containers = cfg.virtualisation.oci-containers.containers;
        proxy = cfg.services.traefik.proxies.magpie;
      in
      assert lib.assertMsg
        (
          gateway.enable
          && gateway.domain == "api.dora.im"
          && gateway.passwordSecretKey == "password"
          && gateway.defaultModelContextWindow == 1048576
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
          && lib.hasPrefix "password:" service.serviceConfig.LoadCredential
          && contextDefaults.serviceConfig.Type == "oneshot"
          && builtins.elem "magpie.service" contextDefaults.after
          && builtins.elem "magpie.service" contextDefaults.partOf
          && proxy.rule == "Host(`${gateway.domain}`)"
          && proxy.target == "http://${gateway.web.bind}:${toString gateway.web.port}"
          && builtins.elem "https://${gateway.domain}/manifest.json" cfg.services.cluster-monitoring.server.publicEndpoints
          && builtins.elem "https://metapi.dora.im/" cfg.services.cluster-monitoring.server.publicEndpoints
          && builtins.elem gateway.dataDir cfg.environment.global-persistence.directories
          && builtins.elem gateway.dataDir cfg.services.restic.backups.borgbase.paths
        )
        "Magpie must serve api.dora.im natively via magpie-cli with doubled SOPS password, loopback binding, and persistent data";
      fra0Pkgs.runCommand "magpie-gateway-test"
        {
          startScript = service.serviceConfig.ExecStart;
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
          touch "$out"
        '';
  };
  dn42ModuleTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."dn42-module-test" =
      let
        bundle = (import ../lib/rake.nix { inherit inputs lib; }) ../nixos/modules/services/networking/dn42;
        hosts = config.flake.nixosConfigurations;
        noDn42 =
          host:
          !(host.services.bird.enable || host.services.strongswan-swanctl.enable)
          # The shared hardware collector retains its historical dn42-prefixed name.
          && !lib.any (
            name: (lib.hasPrefix "dn42-" name && name != "dn42-prom-collector") || lib.hasPrefix "mimic@" name
          ) (lib.attrNames host.systemd.services)
          && !(host.networking.interfaces ? dn42)
          && !(host.networking.nftables.tables ? dn42-raw-notrack)
          && !lib.any (lib.hasInfix "dn42") host.services.smartdns.settings.server
          && !lib.any (lib.hasInfix "/dn42/") host.services.dnsmasq.settings.server;
        minimalHosts = map (name: hosts.${name}.config) [
          "tyo0"
          "sjc2"
        ];
        enabledHosts = map (name: hosts.${name}.config) [
          "fra0"
          "sjc1"
          "cu"
          "arx8"
          "surface"
        ];
        minimalWithDn42 = (hosts.tyo0.extendModules { modules = bundle.all; }).config;
      in
      assert builtins.length bundle.all == 3;
      assert lib.all (module: lib.elem module bundle.all) [
        bundle.base
        bundle.mesh
        bundle.edge
      ];
      assert lib.all (host: !(host.services ? dn42) && noDn42 host) minimalHosts;
      assert !minimalWithDn42.services.dn42.enable && noDn42 minimalWithDn42;
      assert !hosts.fra1.config.services.dn42.enable && noDn42 hosts.fra1.config;
      assert
        builtins.attrNames self.lib.data.dn42.mesh == [
          "cu"
          "fra0"
          "sjc1"
        ];
      assert self.lib.data.dn42.peerAliases.peer2 == "sjc1";
      assert lib.all
        (
          name:
          let
            host = hosts.${name}.config;
          in
          host.services.dn42.role == "border"
          && host.services.dn42.sdwan.isController
          && host.systemd.timers.dn42-sdwan-agent.enable
          && host.services.dn42.mesh.ibgp.enable
        )
        [
          "fra0"
          "sjc1"
          "cu"
        ];
      assert hosts.cu.config.services.dn42.natTPort == 50568;
      assert lib.all (
        host:
        host.services.dn42.enable
        && host.services.bird.enable
        && host.services.strongswan-swanctl.enable
        && host.services.dn42.edge.enable == (host.services.dn42.role == "border")
        && (host.systemd.services ? stayrtr-dn42) == (host.services.dn42.role == "border")
        && lib.elem "/dn42/dn42" host.services.smartdns.settings.nameserver
      ) enabledHosts;
      fra0Pkgs.runCommand "dn42-module-test" { } ''
        touch "$out"
      '';
  };
  dn42SdwanTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."dn42-sdwan-state-test" =
      let
        services = config.flake.nixosConfigurations.fra0.config.systemd.services;
      in
      fra0Pkgs.runCommand "dn42-sdwan-state-test"
        {
          nativeBuildInputs = with fra0Pkgs; [
            python3
            bash
            jq
            util-linux
            coreutils
            gnugrep
            iproute2
          ];
          DN42_SDWAN_CONTROLLER_SCRIPT = builtins.head services.dn42-sdwan-controller.restartTriggers;
          DN42_SDWAN_AGENT_SCRIPT = builtins.head services.dn42-sdwan-agent.restartTriggers;
          DN42_SDWAN_CHARON_PRESTART = services.strongswan-swanctl.preStart;
          DN42_POLICY_ROUTING_SCRIPT = services.dn42-policy-routing.script;
        }
        ''
          mkdir -p tests nixos/modules/services/networking/dn42
          cp ${../tests/dn42-sdwan-state-test.py} tests/dn42-sdwan-state-test.py
          cp ${../nixos/modules/services/networking/dn42/sdwan-state.sh} nixos/modules/services/networking/dn42/sdwan-state.sh
          cp ${../nixos/modules/services/networking/dn42/sdwan-state.jq} nixos/modules/services/networking/dn42/sdwan-state.jq
          python3 -B tests/dn42-sdwan-state-test.py -v
          touch "$out"
        '';
  };
  tailscaleRecoveryTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."tailscale-recovery-test" =
      let
        cu = config.flake.nixosConfigurations.cu.config;
        arx8 = config.flake.nixosConfigurations.arx8.config;
        service = cu.systemd.services.tailscale-setup;
        inherit (service) script;
      in
      assert lib.elem false cu.services.smartdns.settings.dualstack-ip-selection;
      assert lib.elem false arx8.services.smartdns.settings.dualstack-ip-selection;
      assert cu.services.tailscalePeerRelay.enable && cu.services.tailscalePeerRelay.port == 50565;
      assert lib.hasInfix "udp dport { 3478, 41641, 41642, 50565 }"
        arx8.networking.nftables.tables.overlay-underlay-isolation.content;
      assert lib.hasInfix "tailscale set --relay-server-port=50565" script;
      assert service.serviceConfig.Restart == "always";
      assert lib.hasInfix "while true" script;
      assert lib.hasInfix "NeedsLogin|NoState" script;
      assert lib.hasInfix "--auth-key \"file:$preauth_key\"" script;
      assert !(lib.hasInfix "AUTH_KEY=$(cat" script);
      fra0Pkgs.runCommand "tailscale-recovery-test" { } "touch $out";
  };
  localWebuiConfigTest = {
    "x86_64-linux"."local-webui-config-test" =
      let
        host = config.flake.nixosConfigurations.arx8;
        cfg = host.config;
      in
      host.pkgs.runCommand "local-webui-config-test"
        {
          nativeBuildInputs = [ host.pkgs.python3 ];
          LOCAL_WEBUI_CONFIG = builtins.unsafeDiscardStringContext (
            builtins.toJSON {
              inherit (cfg.services.open-webui) environment host;
              inherit (cfg.systemd.services.open-webui) preStart;
              strataPort = cfg.ports.strata;
              swapPort = cfg.services.llama-swap.port;
            }
          );
        }
        ''
          python3 -B ${../tests/test-open-webui-local-config.py} -v
          touch "$out"
        '';
  };
  aiAgentConfigTest = {
    "x86_64-linux"."ai-agent-config-test" =
      let
        cfg = config.flake.nixosConfigurations.arx8.config;
        hm = cfg.home-manager.users.tippy;
        packages = map lib.getName cfg.environment.systemPackages;
        homePackages = map lib.getName hm.home.packages;
        pkgs = config.flake.nixosConfigurations.arx8.pkgs;
        hermes = hm.services.hermes-agent;
        paseo = cfg.services.paseo;
        paseoService = cfg.systemd.services.paseo;
        paseoProviders = paseo.settings.agents.providers;
        strata = cfg.systemd.services.strata;
        strataRunConfig = cfg.systemd.services.strata.preStart;
        piSettings = builtins.fromJSON (
          builtins.unsafeDiscardStringContext hm.home.file.".pi/agent/settings.json".text
        );
        piLlamaSwapExtension = builtins.elemAt piSettings.extensions 1;
        piLlamaSwapExtensionText = builtins.readFile ../home-manager/modules/tippy/config.nix;
        piAuthSeed = builtins.unsafeDiscardStringContext hm.home.activation.seedPiNewApiCredential.data;
      in
      assert cfg.services.local-llm.workbench.enable;
      assert !(lib.elem "omp" packages);
      assert lib.elem "pi" packages;
      assert !(lib.elem "cc-switch" homePackages);
      assert hermes.enable && hermes.gateway.enable;
      assert hermes.settings.providers.new-api.api == "https://api.dora.im/v1";
      assert hermes.settings.providers.new-api.key_env == "OPENAI_API_KEY";
      assert hermes.settings.providers.local-llama.api == "http://127.0.0.1:8080/v1";
      assert hermes.settings.model.provider == "local-llama";
      assert paseo.enable && paseo.package.pname == "paseo";
      assert paseo.user == "tippy" && paseo.group == "users";
      assert paseo.dataDir == "/var/lib/paseo" && paseo.port == cfg.ports.paseo;
      assert paseo.listenAddress == "0.0.0.0";
      assert !paseo.openFirewall && paseo.hostnames == [ "arx8.ts" ];
      assert paseo.relay.enable && paseo.relay.mode == "hosted" && paseo.inheritUserEnvironment;
      assert paseo.settings.daemon.listen == "0.0.0.0:${toString cfg.ports.paseo}";
      assert paseo.settings.features.webUi.enabled;
      assert lib.all (provider: !paseoProviders.${provider}.enabled) [
        "claude"
        "codex"
        "copilot"
        "opencode"
      ];
      assert paseoProviders.pi.enabled;
      assert !(lib.elem "pi-coding-agent" packages);
      assert lib.elem ".pi" hm.home.global-persistence.directories;
      assert builtins.length piSettings.extensions == 2;
      assert lib.hasInfix "registerProvider(\"strata\"" piLlamaSwapExtensionText;
      assert lib.hasInfix "async refreshModels({ signal })" piLlamaSwapExtensionText;
      assert lib.hasInfix "{ signal }," piLlamaSwapExtensionText;
      assert lib.hasInfix "127.0.0.1:" piLlamaSwapExtensionText;
      assert lib.hasInfix "/v1/models" piLlamaSwapExtensionText;
      assert cfg.services.llama-swap.port == 8080;
      assert lib.hasInfix "https://api.dora.im"
        hm.home.file.".pi/agent/extension-settings/provider-newapi.json".text;
      assert lib.hasInfix "!cat /run/pi/new-api-key" piAuthSeed;
      assert lib.hasInfix ".\"new-api\" //=" piAuthSeed;
      assert lib.hasInfix "install -d -m 700" piAuthSeed;
      assert lib.hasInfix "chmod 600" piAuthSeed;
      assert !(paseoProviders.pi ? additionalModels);
      assert paseoService.serviceConfig.User == "tippy";
      assert lib.elem "multi-user.target" paseoService.wantedBy;
      assert lib.elem "home-manager-tippy.service" paseoService.requires;
      assert lib.elem "home-manager-tippy.service" paseoService.after;
      assert lib.elem "home-tippy-.pi.mount" paseoService.requires;
      assert lib.elem "/var/lib/paseo" paseoService.unitConfig.RequiresMountsFor;
      assert lib.elem cfg.ports.paseo cfg.networking.firewall.interfaces.tailscale0.allowedTCPPorts;
      assert
        !cfg.services.local-llm.settings.strata.enable
        || (
          lib.elem "multi-user.target" strata.wantedBy
          && lib.elem "strata-model-prepare.service" strata.requires
          &&
            builtins.match ".*lazy_load.*idle_unload_s.*600.*host.*0.0.0.0.*allowed_hosts.*arx8.ts.*" strataRunConfig
            != null
          && builtins.match ".*run-iq3_xxs.sh.*" strata.script != null
        );
      assert (cfg.services.local-llm.settings.strata.enable || !(lib.elem "strata-runtime" packages));
      assert (!cfg.services.local-llm.settings.strataUltra.enable || lib.elem "strata-terminal" packages);
      assert cfg.nix.settings.connect-timeout == 2;
      assert cfg.nix.settings.download-attempts >= 8;
      assert cfg.nix.settings.http-connections <= 8;
      assert cfg.nix.settings.max-substitution-jobs <= 16;
      assert !cfg.nix.settings.fallback;
      assert !(lib.elem "https://cache.nixos.org" cfg.nix.settings.substituters);
      assert lib.elem "https://cache.nixos.org/" cfg.nix.settings.substituters;
      assert lib.elem "https://cache.lix.systems?priority=80" cfg.nix.settings.substituters;
      assert lib.elem "https://cache.nixos-cuda.org" cfg.nix.settings.extra-substituters;
      assert lib.elem "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
        cfg.nix.settings.extra-trusted-public-keys;
      assert lib.elem "https://cache.lantian.pub/lantian" cfg.nix.settings.extra-substituters;
      assert lib.elem "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
        cfg.nix.settings.extra-trusted-public-keys;
      assert lib.hasInfix "--port ${toString cfg.ports.strata-ultra}"
        cfg.systemd.services.strata-ultra.script;
      assert !(lib.elem cfg.ports.paseo cfg.networking.firewall.allowedTCPPorts);
      pkgs.runCommand "ai-agent-config-test"
        {
          nativeBuildInputs = [
            pkgs.jq
          ];
        }
        ''
          extension=$(jq -er '.extensions[0]' ${hm.home.file.".pi/agent/settings.json".source})
          test -f "$extension"
          jq -e '.name == "pi-provider-newapi"' "$(dirname "$extension")/package.json" >/dev/null

          grep -q 'registerProvider("strata"' ${piLlamaSwapExtension}
          grep -q 'async refreshModels({ signal })' ${piLlamaSwapExtension}
          grep -q 'http://127.0.0.1:${toString cfg.services.llama-swap.port}/v1/models' \
            ${piLlamaSwapExtension}
          touch "$out"
        '';
  };
  tcpBrutalRoutingTest = {
    "${fra0Pkgs.stdenv.hostPlatform.system}"."tcp-brutal-routing-test" =
      let
        render =
          target:
          let
            module = import ../nixos/modules/optimize/brutal.nix {
              inherit inputs;
              inherit (fra0Pkgs) lib;
              pkgs = fra0Pkgs // {
                writeShellScriptBin = _: text: { outPath = text; };
              };
              config = {
                boot.kernelPackages = fra0Pkgs.linuxPackages;
                optimize.brutal = {
                  inherit target;
                  enable = true;
                  bandwidth = 500;
                  enableIpv4 = true;
                  enableIpv6 = true;
                  extraCidrs = [
                    "198.51.100.0/24"
                    "2001:db8:ffff::/48"
                  ];
                };
              };
            };
            script = lib.removeSuffix "/bin/tcp-brutal-apply-rules" module.config.content.systemd.services.tcp-brutal-china-rules.serviceConfig.ExecStart;
          in
          # The test replaces kernel/proc and binary paths; do not build a kernel.
          fra0Pkgs.writeText "tcp-brutal-${if target == "cn" then "cn" else "non-cn"}-test.sh" (
            builtins.unsafeDiscardStringContext script
          );
      in
      fra0Pkgs.runCommand "tcp-brutal-routing-test"
        {
          nativeBuildInputs = with fra0Pkgs; [
            python3
            bash
            gawk
            coreutils
            gnugrep
          ];
          TCP_BRUTAL_CN_SCRIPT = render "cn";
          TCP_BRUTAL_NON_CN_SCRIPT = render "!cn";
        }
        ''
          mkdir -p tests
          cp ${../tests/tcp-brutal-routing-test.py} tests/tcp-brutal-routing-test.py
          python3 -B tests/tcp-brutal-routing-test.py -v
          touch "$out"
        '';
  };
  antiBalloonUserspaceTest = {
    "x86_64-linux"."anti-balloon-userspace-test" =
      config.flake.nixosConfigurations.sjc2.pkgs.testers.runNixOSTest
        {
          name = "anti-balloon-userspace-pool-limit";
          nodes.machine = {
            imports = [ ../nixos/modules/optimize/anti-balloon.nix ];
            virtualisation.memorySize = 768;
            services.anti-balloon = {
              interval = "1s";
              maxPoolMB = 32;
              safetyMarginMB = 64;
            };
          };
          testScript = ''
            start_all()
            machine.wait_for_unit("multi-user.target")
            machine.wait_for_unit("anti-balloon.service")

            journal = "journalctl -u anti-balloon -b --no-pager"
            machine.wait_until_succeeds(journal + " | grep -F 'virtual pool limit=32 MB'")
            machine.wait_until_succeeds(journal + " | grep -F 'allocated block 1 (32 MB'")
            machine.wait_until_succeeds(journal + " | grep -F 'virtual pool limit reached (32 MB)'")

            machine.succeed("sleep 4")
            machine.succeed("test $(" + journal + " | grep -c 'allocated block') -eq 1")
            machine.succeed(journal + " | grep -F 'total_held=32 MB'")

            machine.succeed("systemctl stop anti-balloon")
            machine.wait_until_succeeds("! systemctl is-active anti-balloon")
          '';
        };
  };
  komariAgentStartupTest = {
    "x86_64-linux"."komari-agent-startup-test" =
      let
        pkgs = config.flake.nixosConfigurations.arx8.pkgs;
        fakeAgent = pkgs.writeShellScriptBin "komari-agent" ''
          set -euo pipefail
          config="$(dirname "$0")/auto-discovery.json"
          if [[ -f "$config" ]]; then
            test "$(<"$config")" = test-registration
          else
            printf '%s\n' test-registration > "$config"
          fi
        '';
        module = import ../nixos/modules/base/komari-agent.nix {
          inherit lib;
          pkgs = pkgs // {
            komari-agent = fakeAgent;
          };
          config = {
            services.komariAgent = {
              enable = true;
              endpoint = "http://unused.invalid";
              reportInterval = 15;
            };
            sops.secrets."komari/agent-auto-discovery-key".path = "/unused";
          };
        };
        start = module.config.content.systemd.services.komari-agent.serviceConfig.ExecStart;
      in
      pkgs.runCommand "komari-agent-startup-test" { } ''
        export RUNTIME_DIRECTORY="$TMPDIR/runtime"
        export STATE_DIRECTORY="$TMPDIR/state"
        export CREDENTIALS_DIRECTORY="$TMPDIR/credentials"
        mkdir -m700 "$RUNTIME_DIRECTORY" "$STATE_DIRECTORY" "$CREDENTIALS_DIRECTORY"
        printf '%s\n' test-key > "$CREDENTIALS_DIRECTORY/agent-auto-discovery-key"
        umask 0077
        ${start}
        test -L "$RUNTIME_DIRECTORY/auto-discovery.json"
        test -s "$STATE_DIRECTORY/auto-discovery.json"
        test "$(stat -c %a "$STATE_DIRECTORY/auto-discovery.json")" = 600
        before="$(stat -c '%i:%Y:%Z' "$STATE_DIRECTORY/auto-discovery.json")"
        rm -r "$RUNTIME_DIRECTORY"
        mkdir -m700 "$RUNTIME_DIRECTORY"
        ${start}
        test "$before" = "$(stat -c '%i:%Y:%Z' "$STATE_DIRECTORY/auto-discovery.json")"
        : > "$CREDENTIALS_DIRECTORY/agent-auto-discovery-key"
        if ${start}; then
          echo 'Empty credentials must fail startup' >&2
          exit 1
        fi
        touch "$out"
      '';
  };
in
{
  flake.checks = lib.foldr lib.recursiveUpdate { } [
    hostToplevels
    koofrTest
    livekitSuiteTest
    rustdeskClusterTest
    desktopEvaluationTest
    wineAudioLaunchersTest
    fluxdownConfigTest
    homepageConfigTest
    bitwigPackageTest
    arx8KernelTest
    gpuStorageConfigTest
    waydroidConfigTest
    umbrielNoctaliaTest
    wallpaperHdrTest
    mihomoSubscriptionTest
    proxyXhttpTest
    mihomoSmartGroupTest
    speedtestWorkerTest
    mactahoeMigrationTest
    mactahoeAppearanceTest
    mactahoeFirefoxTest
    mactahoeStartupAssetsTest
    rimeStateTest
    hostIndependenceTest
    grafanaRuntimeHostsTest
    aiAuthenticationTest
    newApiResponsesPolicyTest
    workbuddyTest
    magpieTest
    dn42ModuleTest
    dn42SdwanTest
    tailscaleRecoveryTest
    localWebuiConfigTest
    aiAgentConfigTest
    tcpBrutalRoutingTest
    antiBalloonUserspaceTest
    komariAgentStartupTest
  ];
}
