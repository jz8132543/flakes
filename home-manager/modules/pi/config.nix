{
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  gatewayExtension = pkgs.writeText "pi-gateway.ts" (builtins.readFile ./gateway.ts);
  llamaSwapExtension = pkgs.writeText "pi-llama-swap.ts" (
    lib.replaceStrings [ "@LLAMA_SWAP_PORT@" ] [ (toString osConfig.services.llama-swap.port) ] (
      builtins.readFile ./llama-swap.ts
    )
  );
  resilienceExtension = pkgs.writeText "pi-resilience.ts" (builtins.readFile ./resilience.ts);
  piGoal = pkgs.callPackage ../../../pkgs/pi-goal { };
in
{
  home.file.".pi/agent/settings.json" = {
    text = builtins.toJSON {
      extensions = [
        "${gatewayExtension}"
        "${llamaSwapExtension}"
        "${piGoal}/.pi/extensions/pi-goal/index.ts"
        "${resilienceExtension}"
      ];
      retry = {
        enabled = true;
        maxRetries = 8;
        baseDelayMs = 3000;
        maxAgentDelayMs = 60000;
        provider = {
          # Let the parsed-stream watchdog fire first; keep a final HTTP timeout as a backstop.
          timeoutMs = 660000;
          maxRetries = 0;
          maxRetryDelayMs = 60000;
        };
      };
    };
  };

  home.file.".pi/agent/skills/pi-goal-writer".source = "${piGoal}/skills/pi-goal-writer";

  home.global-persistence.directories = [ ".pi" ];

  sops.secrets.openai_api_key = { };

  home.activation.seedPiNewApiCredential = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    agent_dir="$HOME/.pi/agent"
    auth_file="$agent_dir/auth.json"
    install -d -m 700 "$agent_dir"
    if [ ! -e "$auth_file" ]; then
      printf '{}\n' > "$auth_file"
      chmod 600 "$auth_file"
    fi
    tmp_file="$(mktemp "$agent_dir/.auth.json.XXXXXX")"
    trap 'rm -f "$tmp_file"' EXIT
    ${pkgs.jq}/bin/jq --arg key '!cat /run/pi/gateway-key' \
      '."gateway" //= {"type":"api_key","key":$key} | del(."new-api")' \
      "$auth_file" > "$tmp_file"
    chmod 600 "$tmp_file"
    mv "$tmp_file" "$auth_file"
    trap - EXIT
  '';
}
