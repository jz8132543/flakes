{ config, lib, ... }:
{
  local-webui-config-test =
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
        python3 -B ${../test-open-webui-local-config.py} -v
        touch "$out"
      '';

  ai-agent-config-test =
    let
      cfg = config.flake.nixosConfigurations.arx8.config;
      hm = cfg.home-manager.users.tippy;
      fraHm = config.flake.nixosConfigurations.fra0.config.home-manager.users.tippy;
      homeManagerService = cfg.systemd.services.home-manager-tippy;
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
      piGoalExtension = builtins.elemAt piSettings.extensions 2;
      piModuleSource = builtins.readFile ../../home-manager/modules/pi/config.nix;
      piResilienceSource = builtins.readFile ../../home-manager/modules/pi/resilience.ts;
      piGatewayExtensionSource = builtins.readFile ../../home-manager/modules/pi/gateway.ts;
      piLlamaSwapExtensionSource = builtins.readFile ../../home-manager/modules/pi/llama-swap.ts;
      piAuthSeed = builtins.unsafeDiscardStringContext hm.home.activation.seedPiNewApiCredential.data;
    in
    assert cfg.services.local-llm.workbench.enable;
    assert !(lib.elem "omp" packages);
    assert lib.elem "pi" packages;
    assert !(lib.elem "cc-switch" homePackages);
    assert hermes.enable && hermes.gateway.enable;
    assert hermes.settings.providers.gateway.api == "https://api.dora.im/v1";
    assert hermes.settings.providers.gateway.key_env == "OPENAI_API_KEY";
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
    assert lib.elem "home-tippy-.pi.mount" homeManagerService.requires;
    assert lib.elem "home-tippy-.pi.mount" homeManagerService.after;
    assert builtins.length piSettings.extensions == 4;
    assert piSettings.retry.enabled;
    assert piSettings.retry.maxRetries == 8;
    assert piSettings.retry.baseDelayMs == 3000;
    assert piSettings.retry.maxAgentDelayMs == 60000;
    assert piSettings.retry.provider.timeoutMs == 660000;
    assert piSettings.retry.provider.maxRetries == 0;
    assert lib.hasInfix "/.pi/extensions/pi-goal/index.ts" piGoalExtension;
    assert lib.hasInfix "agent_before_settle" piResilienceSource;
    assert lib.hasInfix "PI_RESILIENCE_STALL_TIMEOUT_MS" piResilienceSource;
    assert lib.hasInfix "goalIsActive" piResilienceSource;
    assert lib.hasInfix "retryAt" piResilienceSource;
    assert lib.hasInfix "reached its limit" piResilienceSource;
    assert lib.hasInfix "contextWindow: 1048576" piGatewayExtensionSource;
    assert lib.hasInfix "reasoning: true" piGatewayExtensionSource;
    assert lib.hasInfix "xhigh: \"xhigh\"" piGatewayExtensionSource;
    assert lib.hasInfix "max: \"max\"" piGatewayExtensionSource;
    assert lib.hasInfix "registerProvider(\"strata\"" piLlamaSwapExtensionSource;
    assert lib.hasInfix "async refreshModels({ signal })" piLlamaSwapExtensionSource;
    assert lib.hasInfix "{ signal })" piLlamaSwapExtensionSource;
    assert lib.hasInfix "@LLAMA_SWAP_PORT@" piLlamaSwapExtensionSource;
    assert lib.hasInfix "/models" piLlamaSwapExtensionSource;
    assert cfg.services.llama-swap.port == 8080;
    assert lib.hasInfix "registerProvider(\"gateway\"" piGatewayExtensionSource;
    assert lib.hasInfix "https://api.dora.im/v1/models" piGatewayExtensionSource;
    assert lib.hasInfix "writeText \"pi-gateway.ts\"" piModuleSource;
    assert !(fraHm.home.file ? ".pi/agent/settings.json");
    assert !(lib.elem ".pi" fraHm.home.global-persistence.directories);
    assert lib.hasInfix "!cat /run/pi/gateway-key" piAuthSeed;
    assert lib.hasInfix ".\"gateway\" //=" piAuthSeed;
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
        grep -q 'registerProvider("gateway"' "$extension"
        grep -q 'contextWindow: 1048576' "$extension"
        grep -q 'reasoning: true' "$extension"
        grep -q 'thinkingLevelMap' "$extension"

        grep -q 'registerProvider("strata"' ${piLlamaSwapExtension}
        grep -q 'async refreshModels({ signal })' ${piLlamaSwapExtension}
        grep -q 'http://127.0.0.1:${toString cfg.services.llama-swap.port}/v1' \
          ${piLlamaSwapExtension}
        grep -q 'fetch(`''${baseUrl}/models`' ${piLlamaSwapExtension}
        touch "$out"
      '';

  kilo-model-catalog-config-test =
    let
      host = config.flake.nixosConfigurations.arx8;
      hm = host.config.home-manager.users.tippy;
      fraHm = config.flake.nixosConfigurations.fra0.config.home-manager.users.tippy;
      service = hm.systemd.user.services.kilo-model-catalog;
      timer = hm.systemd.user.timers.kilo-model-catalog;
      pluginSource = builtins.readFile ../../home-manager/modules/desktop/vscode/model-catalog.js;
      fetchSource = builtins.readFile ../../home-manager/modules/desktop/vscode/fetch-models.py;
      mergeSource = builtins.readFile ../../home-manager/modules/desktop/vscode/merge-config.py;
      fetcher = host.pkgs.writeText "fetch-models.py" fetchSource;
      merger = host.pkgs.writeText "merge-config.py" mergeSource;
      activationData = builtins.unsafeDiscardStringContext hm.home.activation.syncKiloConfig.data;
    in
    assert !(hm.home.file ? ".config/kilo/kilo.jsonc");
    assert hm.home.activation ? syncKiloConfig;
    assert lib.hasInfix "kilo-merge-config.py" activationData;
    assert lib.hasInfix "kilo-managed-config.json" activationData;
    assert !(fraHm.home.file ? ".config/kilo/kilo.jsonc");
    assert !(fraHm.home.activation ? syncKiloConfig);
    assert !(fraHm.systemd.user.services ? kilo-model-catalog);
    assert !(fraHm.systemd.user.timers ? kilo-model-catalog);
    assert service.Service.Type == "oneshot";
    assert builtins.length service.Service.LoadCredential == 1;
    assert lib.hasPrefix "api-key:" (builtins.head service.Service.LoadCredential);
    assert lib.elem "default.target" service.Install.WantedBy;
    assert timer.Timer.OnStartupSec == "1min";
    assert timer.Timer.OnUnitActiveSec == "12h";
    assert lib.hasInfix "provider.models = models" pluginSource;
    assert lib.hasInfix "reasoningEffort: effort" pluginSource;
    assert lib.hasInfix "MAGPIE_MODELS_URL" fetchSource;
    assert lib.hasInfix "os.replace(temporary_path, path)" fetchSource;
    host.pkgs.runCommand "kilo-model-catalog-config-test"
      {
        nativeBuildInputs = [
          host.pkgs.jq
          host.pkgs.nodejs
          host.pkgs.python3
        ];
        KILO_MODEL_FETCHER = "${fetcher}";
        KILO_CONFIG_MERGER = "${merger}";
      }
      ''
        ${host.pkgs.nodejs}/bin/node --check ${hm.home.file.".config/kilo/plugins/model-catalog.js".source}
        ${host.pkgs.nodejs}/bin/node --check ${hm.home.file.".config/kilo/plugins/star-codex.js".source}
        ${host.pkgs.nodejs}/bin/node --input-type=module -e '
          import assert from "node:assert/strict";
          import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
          import { tmpdir } from "node:os";
          import { join } from "node:path";
          import * as mod from "file://${hm.home.file.".config/kilo/plugins/model-catalog.js".source}";

          assert.deepEqual(Object.keys(mod), ["MagpieModelCatalog"]);
          const tempDir = mkdtempSync(join(tmpdir(), "kilo-catalog-test-"));
          try {
            const catalogFile = join(tempDir, "models.json");
            process.env.KILO_MODEL_CATALOG = catalogFile;
            writeFileSync(catalogFile, JSON.stringify({ models: ["api/one", "api/two", "api/one"] }));
            const hooks = await mod.MagpieModelCatalog();
            const config = { provider: { api: { models: { stale: { name: "stale" } } } } };
            await hooks.config(config);
            assert.deepEqual(Object.keys(config.provider.api.models).sort(), [
              "api/one",
              "api/two",
              "auto/gpt-6.3-astra",
              "omni/gpt-6.3-astra",
            ]);
            for (const model of Object.values(config.provider.api.models)) {
              assert.equal(model.reasoning, true);
              assert.deepEqual(Object.keys(model.variants), ["none", "minimal", "low", "medium", "high", "xhigh", "max"]);
            }
            for (const id of ["omni/gpt-6.3-astra", "auto/gpt-6.3-astra"]) {
              const model = config.provider.api.models[id];
              assert.equal(model.attachment, true);
              assert.deepEqual(model.modalities, {
                input: ["text", "image"],
                output: ["text"],
              });
            }

            writeFileSync(catalogFile, JSON.stringify({ models: [] }));
            const preservedConfig = { provider: { api: { models: { kept: { name: "kept" } } } } };
            await hooks.config(preservedConfig);
            assert.deepEqual(Object.keys(preservedConfig.provider.api.models).sort(), [
              "auto/gpt-6.3-astra",
              "kept",
              "omni/gpt-6.3-astra",
            ]);
          } finally {
            rmSync(tempDir, { recursive: true, force: true });
          }
        '
        ${host.pkgs.python3}/bin/python -c 'import ast, pathlib, sys; ast.parse(pathlib.Path(sys.argv[1]).read_text())' "$KILO_MODEL_FETCHER"
        ${host.pkgs.python3}/bin/python -c 'import ast, pathlib, sys; ast.parse(pathlib.Path(sys.argv[1]).read_text())' "$KILO_CONFIG_MERGER"
        ${host.pkgs.python3}/bin/python ${../../tests/test-kilo-model-catalog.py} -v
        touch "$out"
      '';

  pi-web-model-catalog-config-test =
    let
      host = config.flake.nixosConfigurations.arx8;
      cfg = host.config;
      hm = cfg.home-manager.users.tippy;
      refresh = hm.systemd.user.services.pi-web-model-catalog;
      timer = hm.systemd.user.timers.pi-web-model-catalog;
      gatewayKey = cfg.sops.templates."pi/gateway-key";
    in
    assert hm.services.pi-web.enable;
    assert gatewayKey.owner == hm.home.username && gatewayKey.mode == "0400";
    assert gatewayKey.path == "/run/pi/gateway-key";
    assert refresh.Service.Type == "oneshot";
    assert lib.elem "pi-web.service" refresh.Unit.Requires;
    assert lib.elem "timers.target" timer.Install.WantedBy;
    assert timer.Timer.OnStartupSec == "2min";
    assert timer.Timer.OnUnitActiveSec == "12h";
    host.pkgs.runCommand "pi-web-model-catalog-config-test" { } ''
      extension=$(${host.pkgs.jq}/bin/jq -er '.extensions[0]' ${
        hm.home.file.".pi/agent/settings.json".source
      })
      ${host.pkgs.nodejs_24}/bin/node ${../pi-web-model-catalog-test.mjs} \
        "$extension" ${builtins.head refresh.Service.ExecStart} ${toString hm.services.pi-web.port}
      touch "$out"
    '';
}
