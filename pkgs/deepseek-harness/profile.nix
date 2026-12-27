{
  pkgs,
  src,
  domain,
  port,
  workbuddyUrl,
  workbuddyModel,
}:
let
  kaogongVersion = "1.53.0";
  kaogong = pkgs.fetchurl {
    url = "https://registry.npmjs.org/dsh-kaogong/-/dsh-kaogong-${kaogongVersion}.tgz";
    hash = "sha256-yWzb8WNjnEbsPtZf+dtU8avOGicuDVOBYkBxgsF2G2s=";
  };
  manifest = pkgs.writeText "dsh-profile-manifest.json" (
    builtins.toJSON {
      name = "dsh-profile-web";
      private = true;
      dependencies = {
        dsh-kaogong = kaogongVersion;
        dsh-proxy-auth = "1.0.0";
      };
      dsh.profile.bundles = [
        "@deepseek-ai/dsh-base"
        "@deepseek-ai/dsh-web-app"
        "dsh-kaogong"
      ];
    }
  );
  patch = pkgs.writeText "dsh-server.patch.yml" ''
    - id: webserver
      inject: [webStartup, dshProxyReady]
      config:
        host: 127.0.0.1
        port: ${toString port}
    - id: web-runtime
      config:
        publicUrl: ${builtins.toJSON "https://${domain}"}
        openBrowser: false
        printUrl: false
    - id: connection
      config:
        trustedHosts:
          - ${builtins.toJSON domain}
    - id: authentication-token
      disabled: true
    - id: remote-connection
      disabled: true
    - id: hmr
      disabled: true
    - id: plugin-manager
      disabled: true
    - id: tool-plugin-manager
      disabled: true
    - id: ui-plugin-manager
      disabled: true
    - id: plugin-recommendations
      disabled: true
    - id: client-ui-plugin-recommendations
      disabled: true
    - id: creation-recommendations
      disabled: true
    - id: client-ui-creation-recommendations
      disabled: true
    - id: config-editor
      disabled: true
    - id: settings
      disabled: true
    - id: ui-settings-models
      disabled: true
    - id: session-persistence-jsonl
      disabled: true
    - id: agent-default-model
      config:
        provider: workbuddy
        model: ${builtins.toJSON workbuddyModel}
    - insert:
        - id: proxy-auth
          name: dsh-proxy-auth
        - id: session-persistence-sqlite
          name: '@deepseek-ai/dsh-session-persistence-sqlite'
          config:
            root: !!js dshHomePath('sessions')
            coldAfterDays: 0
            recovery: report
        - id: llm-pi-ai-workbuddy
          name: '@deepseek-ai/dsh-llm-pi-ai/provider'
          config:
            provider: workbuddy
            displayName: WorkBuddy
            apiKeyEnv: DSH_WORKBUDDY_API_KEY
            api: openai-completions
            baseURL: ${builtins.toJSON workbuddyUrl}
            models:
              - id: ${builtins.toJSON workbuddyModel}
  '';
  authManifest = pkgs.writeText "dsh-proxy-auth-manifest.json" (
    builtins.toJSON {
      name = "dsh-proxy-auth";
      version = "1.0.0";
      type = "module";
      exports = "./index.js";
    }
  );
in
pkgs.runCommand "dsh-server-profile" { } ''
  mkdir -p "$out/node_modules/"{dsh-kaogong,dsh-proxy-auth}
  tar -xzf ${kaogong} --strip-components=1 -C "$out/node_modules/dsh-kaogong"
  cp ${authManifest} "$out/node_modules/dsh-proxy-auth/package.json"
  cp ${./proxy-auth.mjs} "$out/node_modules/dsh-proxy-auth/index.js"
  cp ${manifest} "$out/package.json"
  install -m 0644 ${patch} "$out/cordis.patch.yml"
  # A preset owns its entire child list. Generate deployment overrides from
  # the pinned presets rather than keeping copies or enabling runtime installs.
  for preset in standard cordis ptc; do
    ${pkgs.yq-go}/bin/yq -e '
      .[0].insert | map({"id": .id, "config": .config}) |
      del(.[].config.plugins[] | select(.id == "tool-plugin-manager" or .id == "tool-plugin-market"))
    ' "${src}/packages/bundle/web-app/presets/$preset.patch.yml" >> "$out/cordis.patch.yml"
  done
  touch "$out/cordis.yml"
  printf '[]\n' > "$out/empty.yml"
''
