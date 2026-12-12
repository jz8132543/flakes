{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  piProviderNewapi = pkgs.fetchFromGitHub {
    owner = "ttimasdf";
    repo = "pi-provider-newapi";
    rev = "v0.5.1";
    hash = "sha256-G5fxLhXPLjnzkJ85BfbGJ3VAthr0EItbh+eWcQl4Q64=";
  };
  arx8 = osConfig.networking.hostName == "arx8";
  piLlamaSwapExtensionText = ''
    import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

    type ModelResponse = {
      data?: Array<{
        id?: unknown;
        context_length?: unknown;
        max_tokens?: unknown;
      }>;
    };

    export default function (pi: ExtensionAPI) {
      pi.registerProvider("strata", {
        name: "Local llama-swap",
        baseUrl: "http://127.0.0.1:${toString osConfig.services.llama-swap.port}/v1",
        api: "openai-completions",
        apiKey: "sk-local",
        models: [],
        async refreshModels({ signal }) {
          const response = await fetch(
            "http://127.0.0.1:${toString osConfig.services.llama-swap.port}/v1/models",
            { signal },
          );
          if (!response.ok) {
            throw new Error(`llama-swap model discovery failed with HTTP ''${response.status}`);
          }

          const payload = (await response.json()) as ModelResponse;
          if (!Array.isArray(payload.data)) {
            throw new Error("llama-swap model discovery returned an invalid catalog");
          }

          return payload.data
            .filter((model): model is typeof model & { id: string } =>
              typeof model.id === "string" && model.id.length > 0
            )
            .map(({ id, context_length, max_tokens }) => ({
              id,
              name: id,
              reasoning: false,
              input: ["text" as const],
              cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
              contextWindow: typeof context_length === "number" ? context_length : 1048576,
              maxTokens: typeof max_tokens === "number" ? max_tokens : 8192,
            }));
        },
      });
    }
  '';
  piLlamaSwapExtension = pkgs.writeText "pi-llama-swap.ts" piLlamaSwapExtensionText;
in
{
  home.file = {
    ".ssh/id_ed25519.pub" = {
      source = pkgs.writeText "pub" config.lib.self.data.ssh.i;
      force = true;
    };
    ".pi/agent/settings.json" = lib.mkIf arx8 {
      text = builtins.toJSON {
        extensions = [
          "${piProviderNewapi}/index.ts"
          "${piLlamaSwapExtension}"
        ];
      };
    };
    ".pi/agent/extension-settings/provider-newapi.json" = lib.mkIf arx8 {
      text = builtins.toJSON {
        version = 1;
        providers.new-api = {
          baseUrl = "https://api.dora.im";
          modelApiOverrides = { };
        };
        settings.onboardingWarnCountdown = 0;
      };
    };
  };
  home.global-persistence = {
    directories = [
      ".cache/nix"
      ".gemini"
      ".android"
      ".config/kilo"
      ".local/share/kilo"
      ".local/state/kilo"
    ]
    ++ lib.optional arx8 ".pi";
  };
  home.sessionVariables = { };
  sops.secrets.openai_api_key = lib.mkIf arx8 { };
  home.activation.seedPiNewApiCredential = lib.mkIf arx8 (
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      agent_dir="$HOME/.pi/agent"
      auth_file="$agent_dir/auth.json"
      install -d -m 700 "$agent_dir"
      if [ ! -e "$auth_file" ]; then
        printf '{}\n' > "$auth_file"
        chmod 600 "$auth_file"
      fi
      tmp_file="$(mktemp "$agent_dir/.auth.json.XXXXXX")"
      trap 'rm -f "$tmp_file"' EXIT
      ${pkgs.jq}/bin/jq --arg key '!cat /run/pi/new-api-key' \
        '."new-api" //= {"type":"api_key","key":$key}' \
        "$auth_file" > "$tmp_file"
      chmod 600 "$tmp_file"
      mv "$tmp_file" "$auth_file"
      trap - EXIT
    ''
  );
  # home.activation.syncOwnerPermissions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
  #   sync_permissions() {
  #     local target_dir="$1"
  #     if [ -d "$target_dir" ]; then
  #       echo "Syncing permissions in $target_dir..."
  #       find "$target_dir" -mindepth 1 | while read -r item; do
  #         owner_perms=$(stat -c "%u" "$item")
  #         perms=$(stat -c "%a" "$item")
  #         owner_digit="''${perms:0:1}"
  #         new_perms="''${owner_digit}''${perms:1:1}''${owner_digit}''${perms:1:1}''${owner_digit}''${perms:1:1}"
  #         chmod "$new_perms" "$item" || true
  #       done
  #     fi
  #   }
  #   sync_permissions "/home/tippy/source"
  # '';

  home.packages = with pkgs; [
    duf
    sops
    home-manager
  ];
}
