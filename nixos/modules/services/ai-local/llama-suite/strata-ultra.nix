{
  config,
  lib,
  nixosModules,
  pkgs,
  ...
}:
let
  cfg = config.services.local-llm.settings.strataUltra;
  modelName = "qwen4-35b-a3b-ultra";
  modelDir = cfg.dataDir;
  xdgData = "${modelDir}/xdg-data";
  xdgConfig = "${modelDir}/xdg-config";
  xdgState = "${modelDir}/xdg-state";
  installDir = "${xdgData}/strata/install";
  strata = pkgs.strata-terminal;
  strataExe = lib.getExe strata;
  setupArgs = [
    "install"
    "--"
    "--family"
    "qwen4-35b-a3b"
    "--model"
    "Ultra"
    "--context"
    (toString cfg.context)
    "--vision"
    "no"
    "--ple"
    "q4"
    "--source"
    "auto"
    "--data-dir"
    modelDir
    "--models-dir"
    "${modelDir}/models"
    "--host"
    "0.0.0.0"
    "--port"
    (toString cfg.port)
    "--no-browser"
    "--mtp"
    "off"
    "--yes"
    "--no-start"
    "--output"
    "jsonl"
  ];
  configFile = "${installDir}/strata-${modelName}.json";
  proxyEnv = lib.optionalAttrs (cfg.proxy != null) {
    HTTPS_PROXY = cfg.proxy;
    HTTP_PROXY = cfg.proxy;
    ALL_PROXY = cfg.proxy;
  };
  modelId = "strata/${modelName}";
in
{
  imports = [ nixosModules.services.ai-local.settings ];

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ strata ];
    systemd.services.strata-ultra-prepare = {
      description = "Prepare Qwen4-35B-A3B Ultra with Strata";
      wants = [
        "network-online.target"
        "mihomo.service"
      ];
      after = [
        "network-online.target"
        "mihomo.service"
      ];
      path = [
        config.hardware.nvidia.package
        pkgs.coreutils
      ];
      unitConfig.RequiresMountsFor = modelDir;
      serviceConfig = {
        Type = "oneshot";
        User = "tippy";
        Group = "users";
        RemainAfterExit = true;
        TimeoutStartSec = "infinity";
        SupplementaryGroups = [
          "video"
          "render"
        ];
        ReadWritePaths = [ modelDir ];
      };
      unitConfig.ConditionPathExists = "!${configFile}";
      environment = {
        XDG_DATA_HOME = xdgData;
        XDG_CONFIG_HOME = xdgConfig;
        XDG_STATE_HOME = xdgState;
        STRATA_INSTALL_DIR = installDir;
        HF_ENDPOINT = "https://huggingface.co";
        NO_PROXY = "localhost,127.0.0.1,::1";
      }
      // proxyEnv;
      script = ''
        set -eu
        mkdir -p ${lib.escapeShellArg installDir} ${lib.escapeShellArg xdgConfig} ${lib.escapeShellArg xdgState}
        for item in setup.py strata.py data python strata_cli strata_control serve tools ref metal; do
          if [ ! -e ${lib.escapeShellArg installDir}/"$item" ]; then
            ln -s ${strata}/share/strata/"$item" ${lib.escapeShellArg installDir}/"$item"
          fi
        done
        if [ ! -s ${lib.escapeShellArg configFile} ]; then
          ${strataExe} ${lib.escapeShellArgs setupArgs}
        fi
        test -s ${lib.escapeShellArg configFile}
      '';
    };

    systemd.services.strata-ultra = {
      description = "Qwen4-35B-A3B Ultra OpenAI API (Strata)";
      path = [ config.hardware.nvidia.package ];
      unitConfig.ConditionPathExists = configFile;
      after = [
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      unitConfig.RequiresMountsFor = modelDir;
      serviceConfig = {
        Type = "simple";
        User = "tippy";
        Group = "users";
        SupplementaryGroups = [
          "video"
          "render"
        ];
        TimeoutStartSec = "infinity";
        ReadWritePaths = [ modelDir ];
        IPAddressDeny = "any";
        IPAddressAllow = [
          "localhost"
          "100.64.0.0/10"
          "fd7a:115c:a1e0::/48"
        ];
      };
      environment = {
        XDG_DATA_HOME = xdgData;
        XDG_CONFIG_HOME = xdgConfig;
        XDG_STATE_HOME = xdgState;
        STRATA_INSTALL_DIR = installDir;
      };
      script = ''
        test -s ${lib.escapeShellArg configFile}
        exec ${strataExe} serve --profile ${lib.escapeShellArg configFile} --host 0.0.0.0 --port ${toString cfg.port}
      '';
    };

    services.open-webui.environment = {
      OPENAI_API_BASE_URLS = lib.mkForce "http://127.0.0.1:${toString cfg.port}/v1;http://127.0.0.1:${toString config.ports.strata}/v1;http://127.0.0.1:${toString config.services.llama-swap.port}/v1";
      OPENAI_API_KEYS = lib.mkForce "sk-local;sk-local;sk-local";
    };
    systemd.services.open-webui.environment = {
      OPENAI_API_BASE_URLS = lib.mkForce "http://127.0.0.1:${toString cfg.port}/v1;http://127.0.0.1:${toString config.ports.strata}/v1;http://127.0.0.1:${toString config.services.llama-swap.port}/v1";
      OPENAI_API_KEYS = lib.mkForce "sk-local;sk-local;sk-local";
    };

    services.traefik.proxies.strata-ultra = {
      rule = "Host(`strata-ultra.${config.networking.domain}`)";
      target = "http://127.0.0.1:${toString cfg.port}";
      middlewares = [ "auth" ];
      homepage = {
        title = "Qwen4 Ultra";
        category = "AI";
        icon = "si-ollama";
        description = "Local Qwen4-35B-A3B Ultra model";
        href = "http://${config.networking.hostName}.ts:${toString cfg.port}";
      };
    };

    services.paseo.settings.agents.providers.omp.additionalModels = [
      {
        id = modelId;
        label = "Qwen4 35B A3B Ultra (Strata)";
        isDefault = true;
      }
    ];

    systemd.tmpfiles.rules = [ "d ${modelDir} 0750 tippy users -" ];
  };
}
