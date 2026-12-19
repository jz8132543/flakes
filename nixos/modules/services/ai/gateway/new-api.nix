{
  config,
  lib,
  nixosModules,
  pkgs,
  ...
}:
let
  cfg = config.services.new-api;

  # Match canonical GPT model names, optionally under the OpenAI namespace.
  responsesPatterns = [
    "(?i)^(openai/)?gpt[-][a-zA-Z0-9._=-]+([-:@][a-zA-Z0-9._=-]+)*$"
  ]
  ++ map (family: "^(openai/)?${family}([-:@][a-zA-Z0-9._=-]+)*$") [
    "o[0-9]+(-mini)?-(pro|deep-research)"
    "codex"
    "computer-use-preview"
  ];
  responsesPolicy = cfg.chatCompletionsToResponses;
  responsesPolicyJSON = builtins.toJSON {
    enabled = responsesPolicy.enable;
    all_channels = responsesPolicy.allChannels;
    channel_ids = responsesPolicy.channelIds;
    channel_types = responsesPolicy.channelTypes;
    model_patterns = responsesPolicy.modelPatterns;
  };

  # Zero thresholds also disable each resource check when the monitor is off.
  perfEnabled = if cfg.performanceMonitor.enabled then "true" else "false";
  perfCpu =
    if cfg.performanceMonitor.enabled then toString cfg.performanceMonitor.cpuThreshold else "0";
  perfMemory =
    if cfg.performanceMonitor.enabled then toString cfg.performanceMonitor.memoryThreshold else "0";
  perfDisk =
    if cfg.performanceMonitor.enabled then toString cfg.performanceMonitor.diskThreshold else "0";
  lobechatBootstrap = lib.optionalString cfg.lobeChat.enable ''
    FALLBACK_KEY="$(cat ${
      config.sops.secrets."lobechat/OPENAI_API_KEY".path
    } 2>/dev/null | head -n 1 | tr -d '\n\r' || true)"
    FALLBACK_URL="$(cat ${
      config.sops.secrets."lobechat/OPENAI_PROXY_URL".path
    } 2>/dev/null | head -n 1 | tr -d '\n\r' || true)"

    # Seed the optional LobeChat fallback channel only where LobeChat is enabled.
    if [ -n "$FALLBACK_KEY" ] && [ -n "$FALLBACK_URL" ]; then
      CHANNEL_FB_COUNT="$(runuser -u postgres -- psql -d ${cfg.database.name} -t -A -c "SELECT count(*) FROM channels WHERE name IN ('Fallback-OpenAI-Gateway', '玲碗');" 2>/dev/null || echo "0")"
      if [ "$CHANNEL_FB_COUNT" = "0" ]; then
        runuser -u postgres -- psql -d ${cfg.database.name} -c "
          INSERT INTO channels (
            name, type, key, base_url, models, \"group\", priority, weight, status, created_time
          ) VALUES (
            'Fallback-OpenAI-Gateway', 1, '$FALLBACK_KEY', '$FALLBACK_URL',
            'gemini-2.5-pro,gemini-2.5-flash,gemini-1.5-pro,gemini-1.5-flash,claude-3-5-sonnet-20241022,gpt-4o,deepseek-chat',
            'default', 0, 1, 1, EXTRACT(EPOCH FROM NOW())::bigint
          );
        " >/dev/null 2>&1 || true
      else
        runuser -u postgres -- psql -d ${cfg.database.name} -c "
          UPDATE channels SET key = '$FALLBACK_KEY', base_url = '$FALLBACK_URL', priority = 0
          WHERE name IN ('Fallback-OpenAI-Gateway', '玲碗');
        " >/dev/null 2>&1 || true
      fi
    fi

    # LobeChat's pre-provisioned token is unnecessary on hosts without LobeChat.
    CLEAN_TOKEN_KEY="''${CPA_KEY#sk-}"
    TOKEN_COUNT="$(runuser -u postgres -- psql -d ${cfg.database.name} -t -A -c "SELECT count(*) FROM tokens WHERE name = 'lobechat-default';" 2>/dev/null || echo "0")"
    if [ "$TOKEN_COUNT" = "0" ]; then
      runuser -u postgres -- psql -d ${cfg.database.name} -c "
        INSERT INTO tokens (
          user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, \"group\"
        ) VALUES (
          1, '$CLEAN_TOKEN_KEY', 1, 'lobechat-default', EXTRACT(EPOCH FROM NOW())::bigint,
          0, -1, 0, true, 'default'
        );
      " >/dev/null 2>&1 || true
    else
      runuser -u postgres -- psql -d ${cfg.database.name} -c "
        UPDATE tokens SET key = '$CLEAN_TOKEN_KEY', \"group\" = 'default' WHERE name = 'lobechat-default';
      " >/dev/null 2>&1 || true
    fi
  '';
in
{
  imports = [
    nixosModules.services.podman
    nixosModules.services.postgres
    nixosModules.services.traefik
  ];

  options.services.new-api = {
    enable = lib.mkEnableOption "New API - AI Model Gateway & Management Platform";

    image = lib.mkOption {
      type = lib.types.str;
      default = "docker.io/calciumion/new-api:latest";
      description = "Container image for New API.";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      default = "metapi.${config.networking.domain}";
      description = "Public domain for New API.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = config.ports.new-api;
      description = "Port for New API service.";
    };

    database = {
      host = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "PostgreSQL host.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 5432;
        description = "PostgreSQL port.";
      };
      name = lib.mkOption {
        type = lib.types.str;
        default = "new_api";
        description = "PostgreSQL database name.";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "new_api";
        description = "PostgreSQL database user.";
      };
    };

    oidc = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable Keycloak / OIDC single sign-on integration.";
      };
      issuer = lib.mkOption {
        type = lib.types.str;
        default = "https://sso.${config.networking.domain}/realms/users";
        description = "OIDC Issuer URL (Keycloak realm URL).";
      };
      clientId = lib.mkOption {
        type = lib.types.str;
        default = "new-api";
        description = "OIDC Client ID in Keycloak.";
      };
      clientSecretKey = lib.mkOption {
        type = lib.types.str;
        default = "new-api/oidc_client_secret";
        description = "SOPS secret path for OIDC Client Secret.";
      };
    };

    lobeChat = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable LobeChat fallback credentials, channel, and pre-provisioned token.";
      };
    };

    internalTokenFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/new-api/internal-token";
      description = "Path to the file containing the deterministic internal API token for downstream AI services.";
    };

    chatCompletionsToResponses = lib.mkOption {
      default = { };
      description = ''
        Manage NewAPI's global Chat Completions to Responses policy, enabled by
        default for every instance of this service. Null leaves the persisted
        runtime policy unmanaged; enable = false writes a disabled policy.
        Returning to null does not remove a previously persisted policy.
        Matching uses the requested model before channel mapping, and request-body
        passthrough bypasses conversion. Patterns select a protocol, not availability.
      '';
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            enable = lib.mkEnableOption "native Chat Completions to Responses conversion" // {
              default = true;
            };
            allChannels = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Apply to existing and future channels regardless of their IDs or types.";
            };
            channelIds = lib.mkOption {
              type = lib.types.listOf lib.types.ints.positive;
              default = [ ];
              description = "Channel IDs selected when allChannels is false.";
            };
            channelTypes = lib.mkOption {
              type = lib.types.listOf lib.types.ints.positive;
              default = [ ];
              description = "Native channel types selected when allChannels is false.";
            };
            modelPatterns = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = responsesPatterns;
              description = ''
                Go regular expressions selecting models for Responses conversion.
                Defaults match canonical gpt-* names, optionally under the
                openai/ namespace, case-insensitively, and retain the non-GPT
                compatibility families. Custom provider prefixes and aliases do
                not inherit Responses conversion from a gpt substring. This is
                an explicit protocol choice, not an inference of exclusive
                endpoint support.
                Override or extend the defaults for known upstream contracts;
                these predicates do not advertise or authorize models.
              '';
            };
          };
        }
      );
    };

    # Disable the host-load guard by default so CPU, memory or disk usage does
    # not cause New-API to reject relay requests with HTTP 503.
    performanceMonitor = {
      enabled = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Enable New-API's system overload guard. Disabled by default so the
          gateway never answers relay requests with HTTP 503
          "system memory/cpu/disk overloaded" when the host is busy.
        '';
      };

      cpuThreshold = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 95;
        description = "CPU usage percentage above which requests are rejected. 0 disables the check.";
      };

      memoryThreshold = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 95;
        description = "Memory usage percentage above which requests are rejected. 0 disables the check.";
      };

      diskThreshold = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 95;
        description = "Disk usage percentage above which requests are rejected. 0 disables the check.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          responsesPolicy == null
          || !responsesPolicy.enable
          || (
            responsesPolicy.modelPatterns != [ ]
            && lib.all (pattern: builtins.match "[[:space:]]*" pattern == null) responsesPolicy.modelPatterns
          );
        message = "services.new-api.chatCompletionsToResponses: an enabled policy requires non-empty, non-blank modelPatterns.";
      }
      {
        assertion =
          responsesPolicy == null
          || !responsesPolicy.enable
          || responsesPolicy.allChannels
          || responsesPolicy.channelIds != [ ]
          || responsesPolicy.channelTypes != [ ];
        message = "services.new-api.chatCompletionsToResponses: an enabled policy with allChannels = false requires channelIds or channelTypes.";
      }
    ];

    # 自动在本地 PostgreSQL 中创建数据库与角色
    services.postgresql =
      lib.mkIf (cfg.database.host == "127.0.0.1" || cfg.database.host == "localhost")
        {
          ensureDatabases = [ cfg.database.name ];
          ensureUsers = [
            {
              name = cfg.database.user;
              ensureDBOwnership = true;
            }
          ];
        };

    # Declare only credentials consumed by this host's enabled New-API integrations.
    sops.secrets = lib.mkMerge [
      {
        "password" = { };
        "openai_api_key" = { };
      }
      (lib.mkIf cfg.lobeChat.enable {
        "lobechat/OPENAI_API_KEY" = { };
        "lobechat/OPENAI_PROXY_URL" = { };
      })
      (lib.mkIf cfg.oidc.enable {
        ${cfg.oidc.clientSecretKey} = { };
      })
    ];

    sops.templates."new-api-env" = lib.mkIf cfg.oidc.enable {
      content = ''
        OIDC_CLIENT_SECRET=${config.sops.placeholder.${cfg.oidc.clientSecretKey}}
      '';
    };

    # 容器服务配置
    virtualisation.oci-containers.containers.new-api = {
      inherit (cfg) image;
      autoStart = true;
      log-driver = "json-file";
      extraOptions = [
        "--network=host"
        "--pull=missing"
      ];
      environment = {
        PORT = toString cfg.port;
        SQL_DSN = "postgres://${cfg.database.user}@${cfg.database.host}:${toString cfg.database.port}/${cfg.database.name}?sslmode=disable";
        GLOBAL_WEB_REDIRECT_URL = "https://${cfg.domain}";
        TZ = config.time.timeZone;
        NODE_TYPE = "master";
      }
      // lib.optionalAttrs cfg.oidc.enable {
        OIDC_ENABLED = "true";
        OIDC_ISSUER = cfg.oidc.issuer;
        OIDC_CLIENT_ID = cfg.oidc.clientId;
        OIDC_REDIRECT_URI = "https://${cfg.domain}/oauth/oidc/callback";
      };
      environmentFiles = lib.optional cfg.oidc.enable config.sops.templates."new-api-env".path;
      volumes = [
        "/var/lib/new-api:/data"
      ];
    };

    systemd.services.podman-new-api = {
      after = [ "postgresql.service" ];
      requires = [ "postgresql.service" ];
    };

    # 自动化初始化超级管理员账号 'i' 并自动预置直连本地 CPA 的渠道 (开箱即用)
    systemd.services.new-api-bootstrap = {
      description = "Bootstrap New API administrator 'i' and CPA channel";
      wantedBy = [ "multi-user.target" ];
      after = [
        "podman-new-api.service"
        "postgresql.service"
      ];
      requires = [
        "podman-new-api.service"
        "postgresql.service"
      ];
      path = [
        pkgs.util-linux
        pkgs.gawk
        config.services.postgresql.package
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        PASS="$(cat ${config.sops.secrets."password".path} | tr -d '\n\r')"

        # 等待 New API 在本地端口启动就绪
        for i in $(seq 1 30); do
          if ${pkgs.curl}/bin/curl -s -f http://127.0.0.1:${toString cfg.port}/api/status >/dev/null 2>&1; then
            break
          fi
          sleep 1
        done

        # 检查 users 表是否已由 new-api 容器完成初始化
        TABLE_EXISTS="$(runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 -d ${cfg.database.name} -t -A -c "SELECT to_regclass('public.users');")"
        if [ "$TABLE_EXISTS" = "users" ]; then
          runuser -u postgres -- psql -d ${cfg.database.name} -c "CREATE EXTENSION IF NOT EXISTS pgcrypto;" >/dev/null 2>&1 || true

          # 检查是否存在用户 'i'
          USER_I_COUNT="$(runuser -u postgres -- psql -d ${cfg.database.name} -t -A -c "SELECT count(*) FROM users WHERE username = 'i';" 2>/dev/null || echo "0")"
          if [ "$USER_I_COUNT" = "0" ]; then
            # 将默认的初始管理员(id=1)更新为 'i'，并同步密码为 SOPS 的主密码
            runuser -u postgres -- psql -d ${cfg.database.name} -c "
              UPDATE users 
              SET username = 'i', 
                  display_name = 'i', 
                  password = crypt('$PASS', gen_salt('bf')) 
              WHERE id = 1;
            " >/dev/null 2>&1 || true
          else
            # 用户 'i' 已存在，确保密码为 SOPS 的主密码
            runuser -u postgres -- psql -d ${cfg.database.name} -c "
              UPDATE users 
              SET password = crypt('$PASS', gen_salt('bf')) 
              WHERE username = 'i';
            " >/dev/null 2>&1 || true
          fi

          # 自动注册/更新直连本地 CPA 的渠道 (CPA-Local-Gateway)
          CPA_KEY="$(cat ${
            config.sops.secrets."openai_api_key".path
          } 2>/dev/null | head -n 1 | tr -d '\n\r' || true)"
          if [ -z "$CPA_KEY" ]; then
            CPA_KEY="$PASS"
          fi

          # 渠道 1: CPA (优先级 10，主渠道)
          CPA_MODELS="gemini-3-flash,gemini-3.8-flash,gemini-3.8-flash-high,gemini-3.8-flash-lite,gemini-3.7-flash,gemini-3.7-flash-high,gemini-3.6-flash,gemini-3.6-flash-high,gemini-3.5-flash,gemini-3.5-flash-lite,gemini-3.1-flash,gemini-3.1-flash-lite,gemini-3.1-flash-image,gemini-3.1-pro,gemini-3.1-pro-low,gemini-3-pro,gemini-2.5-flash,gemini-1.5-flash,gemini-pro-agent,claude-sonnet-4-6,claude-opus-4-6,claude-opus-4-6-thinking,claude-3-5-sonnet,claude-3-5-sonnet-20241022,claude-3-7-sonnet,kimi-k2,kimi-k2-thinking,kimi-k2.5,kimi-k2.6,kimi-k2.7,kimi-k2.7-code,kimi-k2.7-code-highspeed,kimi-k2.8,kimi-k2.8-code,kimi-k3,kimi-k3-256k,gpt-oss-120b,gpt-oss-120b-medium,sora-2,sora-2-pro,step-5-preview,glm-5.3,deepseek-v4.1-flash,step-3.7-flash,stepaudio-2.5-asr,stepaudio-2.5-tts,qwen3-vl,bge-m3,companion-pro,companion-flash,local-rp-model"
          CPA_MAPPING='{"gemini-3.8-flash":"gemini-3.8-flash-high","gemini-3.8-flash-lite":"gemini-3.8-flash-high","gemini-3.7-flash":"gemini-3.7-flash-high","gemini-3.6-flash":"gemini-3.6-flash-high","gemini-3.5-flash":"gemini-3.5-flash-lite","gemini-3.1-flash":"gemini-3.1-flash-lite","gemini-3.1-pro":"gemini-3.1-pro-low","gemini-3-pro":"gemini-3.1-pro-low","gemini-2.5-flash":"gemini-3-flash","gemini-1.5-flash":"gemini-3-flash","claude-opus-4-6":"claude-opus-4-6-thinking","claude-3-5-sonnet":"claude-sonnet-4-6","claude-3-5-sonnet-20241022":"claude-sonnet-4-6","claude-3-7-sonnet":"claude-sonnet-4-6","kimi-k2.7":"kimi-k2.7-code","gpt-oss-120b":"gpt-oss-120b-medium","companion-pro":"step-5-preview","companion-flash":"deepseek-v4.1-flash","local-rp-model":"step-5-preview"}'
          CHANNEL_CPA_COUNT="$(runuser -u postgres -- psql -d ${cfg.database.name} -t -A -c "SELECT count(*) FROM channels WHERE name IN ('CPA', 'CPA-Local-Gateway');" 2>/dev/null || echo "0")"
          if [ "$CHANNEL_CPA_COUNT" = "0" ]; then
            runuser -u postgres -- psql -d ${cfg.database.name} -c "
              INSERT INTO channels (
                name, type, key, base_url, models, \"group\", priority, weight, status, created_time, test_model, model_mapping
              ) VALUES (
                'CPA',
                1,
                '$CPA_KEY',
                'http://127.0.0.1:8317',
                '$CPA_MODELS',
                'default',
                10,
                1,
                1,
                EXTRACT(EPOCH FROM NOW())::bigint,
                'gemini-3-flash',
                '$CPA_MAPPING'
              );
            " >/dev/null 2>&1 || true
          else
            runuser -u postgres -- psql -d ${cfg.database.name} -c "
              UPDATE channels 
              SET key = '$CPA_KEY', base_url = 'http://127.0.0.1:8317', priority = 10, test_model = 'gemini-3-flash', models = '$CPA_MODELS', model_mapping = '$CPA_MAPPING'
              WHERE name IN ('CPA', 'CPA-Local-Gateway');
            " >/dev/null 2>&1 || true
          fi

          ${lobechatBootstrap}

          # 4. 签发供本机 AI 服务（MCP / Persona Engine 等）调用的固定内部 Token
          CLEAN_INTERNAL_KEY="$(printf 'new-api-internal-token:%s' "$PASS" | sha256sum | awk '{print $1}' | cut -c1-48)"
          INTERNAL_TOKEN_RAW="sk-$CLEAN_INTERNAL_KEY"

          mkdir -p /var/lib/new-api
          echo -n "$INTERNAL_TOKEN_RAW" > ${cfg.internalTokenFile}
          chmod 0644 ${cfg.internalTokenFile}

          INTERNAL_TOKEN_COUNT="$(runuser -u postgres -- psql -d ${cfg.database.name} -t -A -c "SELECT count(*) FROM tokens WHERE name = 'ai-internal-service';" 2>/dev/null || echo "0")"
          if [ "$INTERNAL_TOKEN_COUNT" = "0" ]; then
            runuser -u postgres -- psql -d ${cfg.database.name} -c "
              INSERT INTO tokens (
                user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, \"group\"
              ) VALUES (
                1,
                '$CLEAN_INTERNAL_KEY',
                1,
                'ai-internal-service',
                EXTRACT(EPOCH FROM NOW())::bigint,
                0,
                -1,
                0,
                true,
                'default'
              );
            " >/dev/null 2>&1 || true
          else
            runuser -u postgres -- psql -d ${cfg.database.name} -c "
              UPDATE tokens 
              SET key = '$CLEAN_INTERNAL_KEY', \"group\" = 'default', status = 1, unlimited_quota = true 
              WHERE name = 'ai-internal-service';
            " >/dev/null 2>&1 || true
          fi

          # 5. 向 options 表幂等注入 OIDC 与免配置选项
          OPTIONS_TABLE="$(runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 -d ${cfg.database.name} -t -A -c "SELECT to_regclass('public.options');")"
          if [ "$OPTIONS_TABLE" = "options" ]; then
            upsert_opt() {
              local opt_key="$1"
              local opt_val="$2"
              # psql quotes variables as SQL literals; -c does not interpolate them.
              runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 -d ${cfg.database.name} \
                --set=opt_key="$opt_key" --set=opt_val="$opt_val" >/dev/null <<'SQL'
                INSERT INTO options (key, value) VALUES (:'opt_key', :'opt_val')
                ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
        SQL
            }

            upsert_opt "PasswordLoginEnabled" "true"
            # OAuth account creation uses RegisterEnabled, not PasswordRegisterEnabled.
            upsert_opt "RegisterEnabled" "false"
            upsert_opt "PasswordRegisterEnabled" "false"
            upsert_opt "EmailVerificationEnabled" "false"

            # New-API hot-loads options at SYNC_FREQUENCY (60s by default).
            # Restarting its service here would also stop this dependent unit.
            upsert_opt "performance_setting.monitor_enabled" "${perfEnabled}"
            upsert_opt "performance_setting.monitor_cpu_threshold" "${perfCpu}"
            upsert_opt "performance_setting.monitor_memory_threshold" "${perfMemory}"
            upsert_opt "performance_setting.monitor_disk_threshold" "${perfDisk}"

            ${lib.optionalString (responsesPolicy != null) ''
              upsert_opt "global.chat_completions_to_responses_policy" ${lib.escapeShellArg responsesPolicyJSON}
            ''}

            ${lib.optionalString cfg.oidc.enable ''
              OIDC_SEC="$(cat ${
                config.sops.secrets.${cfg.oidc.clientSecretKey}.path
              } 2>/dev/null | tr -d '\n\r' || true)"
              upsert_opt "OIDCEnabled" "true"
              upsert_opt "OIDCClientId" "${cfg.oidc.clientId}"
              if [ -n "$OIDC_SEC" ]; then
                upsert_opt "OIDCClientSecret" "$OIDC_SEC"
              fi
              upsert_opt "OIDCWellKnown" "${cfg.oidc.issuer}/.well-known/openid-configuration"
              upsert_opt "OIDCAuthorizationEndpoint" "${cfg.oidc.issuer}/protocol/openid-connect/auth"
              upsert_opt "OIDCTokenEndpoint" "${cfg.oidc.issuer}/protocol/openid-connect/token"
              upsert_opt "OIDCUserinfoEndpoint" "${cfg.oidc.issuer}/protocol/openid-connect/userinfo"
            ''}
          ${lib.optionalString (responsesPolicy != null) ''
            else
              echo "Cannot persist NewAPI Responses policy: options table is missing" >&2
              exit 1
          ''}
          fi
        ${lib.optionalString (responsesPolicy != null) ''
          else
            echo "Cannot persist NewAPI Responses policy: users table is missing" >&2
            exit 1
        ''}
        fi
      '';
    };

    # Traefik 反向代理
    services.traefik.proxies.new-api = {
      rule = "Host(`${cfg.domain}`)";
      target = "http://127.0.0.1:${toString cfg.port}";
    };

    # 状态持久化与目录创建
    systemd.tmpfiles.rules = [
      "d /var/lib/new-api 0755 root root -"
    ];

    environment.global-persistence.directories = [
      "/var/lib/new-api"
    ];
  };
}
