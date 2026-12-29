{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.haproxy;
  certDirectory = config.security.acme.certs.main.directory;
  trustedProxyRules = lib.optionalString (cfg.trustedProxyCIDRs != [ ]) ''
    acl cdn_edge src ${lib.concatMapStringsSep " " quote cfg.trustedProxyCIDRs}
    tcp-request connection expect-proxy layer4 if cdn_edge
  '';
  safeForwardedHeaders = forwardedPort: ''
    http-request del-header Forwarded
    http-request del-header X-Forwarded-For
    http-request del-header X-Forwarded-Host
    http-request del-header X-Forwarded-Port
    http-request del-header X-Forwarded-Proto
    http-request del-header X-Real-IP
    http-request set-header X-Forwarded-Host %[req.hdr(host)]
    http-request set-header X-Forwarded-Port ${
      if forwardedPort == null then "%[fc_dst_port]" else toString forwardedPort
    }
    http-request set-header X-Forwarded-Proto https
    option forwardfor
  '';

  proxyType = lib.types.submodule {
    options = {
      rule = lib.mkOption {
        type = lib.types.str;
        description = "Host/path/method match expression for this HTTP route.";
      };
      target = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "HTTP backend URL; null is only valid for deny or redirect routes.";
      };
      middlewares = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Named HAProxy HTTP middleware entries applied before backend selection.";
      };
      priority = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
        description = "Route priority; larger values are evaluated first.";
      };
      entryPoints = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "https"
          "https-alt"
        ];
        description = "HTTP listeners that serve this route.";
      };
      service = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional internal service marker retained while migrating routes.";
      };
      healthCheck = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              port = lib.mkOption { type = lib.types.port; };
              path = lib.mkOption {
                type = lib.types.str;
                default = "/";
              };
              interval = lib.mkOption {
                type = lib.types.str;
                default = "5s";
              };
            };
          }
        );
        default = null;
      };
      homepage = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
        };
        title = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        category = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        href = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        icon = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        description = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        widget = lib.mkOption {
          type = lib.types.nullOr lib.types.attrs;
          default = null;
        };
      };
    };
  };

  middlewareType = lib.types.submodule {
    options = {
      stripPrefix = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      stripPrefixRegex = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      requestHeaders = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
      };
      responseHeaders = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
      };
      removeRequestHeaders = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      removeResponseHeaders = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      allowCIDRs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      redirectTo = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      basicAuth = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
    };
  };

  tcpProxyType = lib.types.submodule {
    options = {
      rule = lib.mkOption {
        type = lib.types.str;
        default = "HostSNI(`*`)";
      };
      target = lib.mkOption { type = lib.types.str; };
      entryPoints = lib.mkOption { type = lib.types.listOf lib.types.str; };
      priority = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
      };
      tls = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      passthrough = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      tlsOptions = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      splice = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      serverNames = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
    };
  };

  customEntryPointType = lib.types.submodule {
    options = {
      address = lib.mkOption { type = lib.types.str; };
      tls = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
      alpn = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
    };
  };

  quote = value: "'${lib.replaceStrings [ "'" ] [ "\\\\'" ] value}'";

  rulePredicate =
    token:
    let
      match = builtins.match "^([A-Za-z]+)\\(`(.*)`\\)$" token;
      parsed =
        if match == null then
          throw "HAProxy route rule contains unsupported token: ${token}"
        else
          {
            function = builtins.elemAt match 0;
            arguments = lib.splitString "`,`" (builtins.elemAt match 1);
          };
      first = builtins.head parsed.arguments;
      second = if builtins.length parsed.arguments > 1 then builtins.elemAt parsed.arguments 1 else null;
      hostFetch = "req.hdr(host),lower,field(1,:)";
      pathPrefixMatch =
        if lib.hasPrefix "/{path:" first && lib.hasSuffix "}" first then
          let
            pattern = lib.removeSuffix "}" (lib.removePrefix "/{path:" first);
          in
          "path -m reg ${quote ("^/" + pattern)}"
        else
          "path_beg ${quote first}";
    in
    if parsed.function == "Host" then
      "${hostFetch} -m str ${quote first}"
    else if parsed.function == "HostRegexp" then
      "${hostFetch} -m reg ${quote first}"
    else if parsed.function == "Path" then
      "path -m str ${quote first}"
    else if parsed.function == "PathPrefix" then
      pathPrefixMatch
    else if parsed.function == "PathRegexp" then
      "path -m reg ${quote first}"
    else if parsed.function == "Method" then
      "method -m str ${quote first}"
    else if parsed.function == "Header" && second != null then
      "req.hdr(${lib.toLower first}) -m str ${quote second}"
    else if parsed.function == "HeadersRegexp" && second != null then
      "req.hdr(${lib.toLower first}) -m reg ${quote second}"
    else if parsed.function == "ClientIP" then
      "src ${quote first}"
    else
      throw "HAProxy route rule function ${parsed.function} is not supported (token: ${token})";

  compileRule =
    rule:
    let
      tokens = builtins.split "([A-Za-z]+\\(`[^`]*`\\)|&&|\\|\\||!|\\(|\\))" rule;
      compileToken =
        token:
        if builtins.isList token then
          let
            value = builtins.head token;
          in
          if value == "&&" then
            " "
          else if value == "||" then
            " or "
          else if value == "!" || value == "(" || value == ")" then
            value
          else
            "{ ${rulePredicate value} }"
        else
          token;
    in
    lib.concatMapStrings compileToken tokens;

  ruleAlternatives =
    rule:
    let
      hostAndPaths = builtins.match "^(.*&&[[:space:]]*)\\((.*)\\)$" rule;
      pathsAndHost = builtins.match "^\\((.*)\\)([[:space:]]*&&[[:space:]]*.*)$" rule;
      inherit (lib) trim;
    in
    if hostAndPaths != null && lib.hasInfix "||" (builtins.elemAt hostAndPaths 1) then
      map (part: builtins.elemAt hostAndPaths 0 + trim part) (
        lib.splitString "||" (builtins.elemAt hostAndPaths 1)
      )
    else if pathsAndHost != null && lib.hasInfix "||" (builtins.elemAt pathsAndHost 0) then
      map (part: trim part + builtins.elemAt pathsAndHost 1) (
        lib.splitString "||" (builtins.elemAt pathsAndHost 0)
      )
    else if lib.hasInfix "||" rule then
      map trim (lib.splitString "||" rule)
    else
      [ rule ];

  targetParts =
    target:
    let
      match = builtins.match "^(https?)://([[][-A-Fa-f0-9:.]+[]]|[-A-Za-z0-9._]+)(:([0-9]+))?(/.*)?$" target;
    in
    if match == null then
      throw "HAProxy HTTP target must be an http(s) URL with a host: ${target}"
    else
      {
        scheme = builtins.elemAt match 0;
        host = builtins.elemAt match 1;
        port =
          let
            explicit = builtins.elemAt match 3;
          in
          if explicit != null then
            explicit
          else if builtins.elemAt match 0 == "https" then
            "443"
          else
            "80";
        path = builtins.elemAt match 4;
      };

  routeName = name: lib.replaceStrings [ "-" "." ] [ "_" "_" ] name;

  proxyPriority =
    item: if item.value.priority != null then item.value.priority else lib.stringLength item.value.rule;

  sortedProxies = lib.sort (left: right: proxyPriority left > proxyPriority right) (
    lib.mapAttrsToList (name: value: { inherit name value; }) cfg.proxies
  );

  middlewareDirectives =
    item:
    let
      routeVariable = "{ var(txn.route_${routeName item.name}) -m bool }";
      renderMiddleware =
        name:
        let
          middleware = cfg.middlewares.${name} or (throw "Unknown HAProxy middleware ${name}");
          directive = command: "${command} if ${routeVariable}";
          allowAclName = "route_${routeName item.name}_${routeName name}_source_allowed";
        in
        lib.optional middleware.basicAuth "http-request auth realm service if ${routeVariable} !{ http_auth(haproxy-auth) }"
        ++ map (cidr: "acl ${allowAclName} src ${quote cidr}") middleware.allowCIDRs
        ++ lib.optional (
          middleware.allowCIDRs != [ ]
        ) "http-request deny if ${routeVariable} !${allowAclName}"
        ++ map directive (
          map (header: "http-request del-header ${header}") middleware.removeRequestHeaders
          ++ lib.mapAttrsToList (
            header: value: "http-request set-header ${header} ${quote value}"
          ) middleware.requestHeaders
          ++ map (header: "http-response del-header ${header}") middleware.removeResponseHeaders
          ++ lib.mapAttrsToList (
            header: value: "http-response set-header ${header} ${quote value}"
          ) middleware.responseHeaders
          ++ map (prefix: "http-request replace-path ^${prefix}(.*)$ \\1") middleware.stripPrefix
          ++ map (pattern: "http-request replace-path ^${pattern}(.*)$ \\1") middleware.stripPrefixRegex
          ++ lib.optional (
            middleware.redirectTo != null
          ) "http-request redirect location ${middleware.redirectTo}%[pathq] code 302"
        );
    in
    lib.concatMapStringsSep "\n" (
      name: lib.concatStringsSep "\n" (renderMiddleware name)
    ) item.value.middlewares;

  routeActions =
    entryPoint:
    lib.concatMapStringsSep "\n" (
      item:
      let
        name = routeName item.name;
        proxy = item.value;
        alternatives = ruleAlternatives proxy.rule;
      in
      lib.optionalString (builtins.elem entryPoint proxy.entryPoints) ''
        ${lib.concatMapStringsSep "\n" (alternative: ''
          http-request set-var(txn.route_${name}) bool(true) if ${compileRule alternative}
          http-request set-var(txn.route_matched) bool(true) if ${compileRule alternative}
        '') alternatives}
        ${middlewareDirectives item}
        ${lib.optionalString (
          proxy.service == "noop@internal"
          && !(lib.any (middleware: cfg.middlewares.${middleware}.redirectTo != null) proxy.middlewares)
        ) "http-request deny if { var(txn.route_${name}) -m bool }"}
      ''
    ) sortedProxies;

  routeBackends =
    entryPoint:
    lib.concatMapStringsSep "\n" (
      item:
      let
        name = routeName item.name;
        proxy = item.value;
      in
      lib.optionalString (builtins.elem entryPoint proxy.entryPoints && proxy.target != null) ''
        use_backend route_${name} if { var(txn.route_${name}) -m bool }
      ''
    ) sortedProxies;

  backendConfig =
    item:
    let
      target = targetParts item.value.target;
      healthCheck = item.value.healthCheck;
      pathRewrite =
        if target.path == null || target.path == "/" then
          ""
        else
          "http-request replace-path ^/(.*)$ ${target.path}\\1\n";
    in
    ''
      mode http
      ${pathRewrite}
      ${lib.optionalString (healthCheck != null) "option httpchk GET ${healthCheck.path}\n"}
      server upstream ${target.host}:${target.port} init-addr libc,none${
        lib.optionalString (target.scheme == "https") " ssl verify none sni str(${target.host})"
      }${
        lib.optionalString (
          healthCheck != null
        ) " check port ${toString healthCheck.port} inter ${healthCheck.interval}"
      }
    '';

  tlsPassthroughLines =
    entryPoint:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        name: proxy:
        let
          ruleSniNames = lib.concatMap (
            token:
            if builtins.isList token then
              let
                match = builtins.match "^HostSNI\\(`(.*)`\\)$" (builtins.head token);
              in
              if match == null then [ ] else [ (builtins.head match) ]
            else
              [ ]
          ) (builtins.split "(HostSNI\\(`[^`]*`\\))" proxy.rule);
          sniNames = if proxy.serverNames != [ ] then proxy.serverNames else ruleSniNames;
          condition =
            if sniNames == [ ] || builtins.elem "*" sniNames then
              "{ req.ssl_hello_type 1 }"
            else
              "{ req.ssl_sni -i ${lib.concatMapStringsSep " " quote sniNames} }";
        in
        lib.optionalString (proxy.passthrough && builtins.elem entryPoint proxy.entryPoints) ''
          use_backend tcp_${routeName name} if ${condition}
        ''
      ) cfg.tcpProxies
    );

  tcpEntryPointPort =
    entryPoint:
    if entryPoint == "dot" then
      853
    else if entryPoint == "ldaps" then
      config.ports.ldaps
    else if entryPoint == "ldap" then
      389
    else if entryPoint == "https-alt" then
      config.environment.altHTTPS
    else
      config.ports.https;

  tcpFrontend =
    name: proxy: entryPoint:
    let
      id = routeName name;
      tlsOptions = lib.optionalString proxy.tls " ssl crt ${certDirectory}/haproxy.pem";
      alpn = lib.optionalString (proxy.tlsOptions == "dot-tls") " alpn dot";
      sniMatch = builtins.match "^HostSNI\\(`(.*)`\\)$" proxy.rule;
      sniName = if sniMatch == null then "*" else builtins.head sniMatch;
      sniCheck = lib.optionalString (proxy.tls && sniName != "*") ''
        tcp-request inspect-delay 5s
        tcp-request content reject if { req.ssl_hello_type 1 } !{ req.ssl_sni -i ${quote sniName} }
        tcp-request content accept if { req.ssl_hello_type 1 }
      '';
    in
    ''
      mode tcp
      bind [::]:${toString (tcpEntryPointPort entryPoint)} v4v6${tlsOptions}${alpn}
      ${lib.optionalString proxy.splice "option splice-auto"}
      ${sniCheck}
      default_backend tcp_${id}_backend
    '';

  tcpBackend = _name: proxy: ''
    mode tcp
    server upstream ${proxy.target} init-addr libc,none
  '';

  routeDomains =
    lib.filter (domain: domain == config.networking.domain || lib.hasSuffix ".dora.im" domain)
      (
        lib.unique (
          lib.concatMap (
            proxy:
            let
              tokens = builtins.split "([A-Za-z]+\\(`[^`]*`\\))" proxy.rule;
              hosts = lib.concatMap (
                token:
                if builtins.isList token && lib.hasPrefix "Host(`" (builtins.head token) then
                  let
                    hostMatch = builtins.match "^Host\\(`([^`]*)`\\)$" (builtins.head token);
                  in
                  if hostMatch == null then [ ] else [ (builtins.head hostMatch) ]
                else if builtins.isList token && lib.hasPrefix "HostRegexp(`" (builtins.head token) then
                  let
                    parts = lib.splitString "$" (builtins.head token);
                    suffix = lib.removeSuffix "`)" (lib.last parts);
                  in
                  if lib.hasPrefix "}." suffix then [ (lib.removePrefix "}." suffix) ] else [ ]
                else
                  [ ]
              ) tokens;
            in
            hosts
          ) (builtins.attrValues cfg.proxies)
        )
      );

  acmeDomain = config.security.acme.certs.main.domain;
  acmeWildcardSuffix = lib.removePrefix "*" acmeDomain;
  coveredByAcmeWildcard =
    domain:
    lib.hasPrefix "*." acmeDomain
    && lib.hasSuffix acmeWildcardSuffix domain
    && !(lib.hasInfix "." (lib.removeSuffix acmeWildcardSuffix domain));
  acmeExtraDomains = lib.filter (
    domain: domain != acmeDomain && !coveredByAcmeWildcard domain
  ) routeDomains;

  authEnabled = lib.any (proxy: builtins.elem "auth" proxy.middlewares) (
    builtins.attrValues cfg.proxies
  );
  # HAProxy uses crypt(3), not Apache's APR1 or LDAP's SHA/SSHA formats.
  authRegex = pkgs.writeText "haproxy-auth-hash.regex" (
    "^[A-Za-z0-9_.@-]+:(\\$2[aby]\\$(0[4-9]|[12][0-9]|3[01])\\$[A-Za-z0-9./]{53}|"
    + "\\$6\\$(rounds=[1-9][0-9]*\\$)?[A-Za-z0-9./]{1,16}\\$[A-Za-z0-9./]{86})$\n"
  );

  certificateBundleScript = pkgs.writeShellScript "haproxy-certificate-bundle" ''
    set -euo pipefail
    fullchain="$1"
    key="$2"
    destination="$3"
    temporaryFile="$(${pkgs.coreutils}/bin/mktemp -- "$destination.XXXXXX")"
    trap '${pkgs.coreutils}/bin/rm -f -- "$temporaryFile"' EXIT
    ${pkgs.coreutils}/bin/cat -- "$fullchain" "$key" > "$temporaryFile"
    ${pkgs.coreutils}/bin/chgrp -- "$4" "$temporaryFile"
    ${pkgs.coreutils}/bin/chmod 0640 "$temporaryFile"
    ${pkgs.coreutils}/bin/mv -f -- "$temporaryFile" "$destination"
  '';
  certificateBundleCommand = lib.escapeShellArgs [
    certificateBundleScript
    "${certDirectory}/fullchain.pem"
    "${certDirectory}/key.pem"
    "${certDirectory}/haproxy.pem"
    cfg.group
  ];

  authConfigScript = pkgs.writeShellScript "haproxy-auth-config" ''
    set -eu
    umask 077
    secretFile="$1"
    configFile="$2"
    outputFile="$3"
    temporaryFile="$(${pkgs.coreutils}/bin/mktemp -- "$outputFile.XXXXXX")"
    trap '${pkgs.coreutils}/bin/rm -f -- "$temporaryFile"' EXIT
    users=0
    {
      printf '%s\n' 'userlist haproxy-auth'
      while IFS= read -r credential || [ -n "$credential" ]; do
        credential="''${credential%$'\r'}"
        [ -n "$credential" ] || continue
        case "$credential" in
          *:*) username="''${credential%%:*}"; passwordHash="''${credential#*:}" ;;
          *) printf '%s\n' 'Invalid HAProxy basic-auth secret format' >&2; exit 1 ;;
        esac
        [ -n "$username" ] || { printf '%s\n' 'Invalid HAProxy basic-auth username' >&2; exit 1; }
        [ -n "$passwordHash" ] || { printf '%s\n' 'Invalid HAProxy basic-auth hash' >&2; exit 1; }
        case "$username" in *[!A-Za-z0-9_.@-]*) printf '%s\n' 'Invalid HAProxy basic-auth username' >&2; exit 1 ;; esac
        if ! ${pkgs.gnugrep}/bin/grep -Eq -f ${authRegex} <<< "$credential"; then
          printf '%s\n' 'Unsupported HAProxy basic-auth credential format' >&2
          exit 1
        fi
        printf "  user %s password '%s'\n" "$username" "$passwordHash"
        users=$((users + 1))
      done < "$secretFile"
    } > "$temporaryFile"
    [ "$users" -gt 0 ] || { printf '%s\n' 'Empty HAProxy basic-auth userlist' >&2; exit 1; }
    if ! ${lib.getExe cfg.package} -c -f "$configFile" -f "$temporaryFile" >/dev/null 2>&1; then
      printf '%s\n' 'HAProxy runtime auth config validation failed' >&2
      exit 1
    fi
    ${pkgs.coreutils}/bin/mv -f -- "$temporaryFile" "$outputFile"
  '';
in
{
  options.services.haproxy = {
    proxies = lib.mkOption {
      type = lib.types.attrsOf proxyType;
      default = { };
      description = "HAProxy HTTP routes with generated ACLs, ordered by priority.";
    };

    middlewares = lib.mkOption {
      type = lib.types.attrsOf middlewareType;
      default = { };
      description = "Reusable HAProxy HTTP request/response middleware definitions.";
    };

    tcpProxies = lib.mkOption {
      type = lib.types.attrsOf tcpProxyType;
      default = { };
      description = "Named HAProxy TCP routes with optional TLS passthrough.";
    };

    trustedProxyCIDRs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Source CIDRs allowed to send PROXY protocol to shared TCP ingress listeners.";
    };

    ingressTlsInspectRules = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "TCP content rules placed after connection-level PROXY parsing and before TLS inspection.";
    };

    entryPoints = lib.mkOption {
      type = lib.types.attrsOf customEntryPointType;
      default = { };
      description = "Additional HTTP listeners referenced by routes through entryPoints.";
    };
  };

  config = {
    services.haproxy.middlewares.auth.basicAuth = lib.mkDefault true;
    services.haproxy.middlewares."strip-prefix".stripPrefixRegex = lib.mkDefault [ "/[^/]+/" ];

    services.haproxy.frontends = {
      ingress-http = lib.mkAfter ''
        mode http
        bind [::]:${toString config.ports.http} v4v6
        option httplog
        ${routeActions "http"}
        http-request redirect scheme https code 301 unless { var(txn.route_matched) -m bool }
        ${routeBackends "http"}
      '';

      ingress-tcp-443 = lib.mkAfter ''
        mode tcp
        bind [::]:${toString config.ports.https} v4v6
        option splice-auto
        ${trustedProxyRules}
        ${cfg.ingressTlsInspectRules}
        tcp-request inspect-delay 5s
        tcp-request content accept if { req.ssl_hello_type 1 } or { req.payload(0,4) -m str SSH- }
        use_backend ssh-ingress if { req.payload(0,4) -m str SSH- }
        ${tlsPassthroughLines "https"}
        default_backend ingress-tls-backend
      '';

      ingress-tcp-alt = lib.mkAfter ''
        mode tcp
        bind [::]:${toString config.environment.altHTTPS} v4v6
        option splice-auto
        ${trustedProxyRules}
        tcp-request inspect-delay 5s
        tcp-request content accept if { req.ssl_hello_type 1 } or { req.payload(0,4) -m str SSH- }
        use_backend ssh-ingress if { req.payload(0,4) -m str SSH- }
        ${tlsPassthroughLines "https-alt"}
        default_backend ingress-tls-alt-backend
      '';

      ingress-tcp-cdn = lib.mkAfter ''
        mode tcp
        bind 127.0.0.1:18445 accept-proxy
        option splice-auto
        tcp-request inspect-delay 5s
        tcp-request content accept if { req.ssl_hello_type 1 } or { req.payload(0,4) -m str SSH- }
        use_backend ssh-ingress if { req.payload(0,4) -m str SSH- }
        ${tlsPassthroughLines "https"}
        default_backend ingress-tls-backend
      '';

      ingress-tls-http = lib.mkAfter ''
        mode http
        bind 127.0.0.1:18443 accept-proxy ssl crt ${certDirectory}/haproxy.pem alpn h2,http/1.1
        option httplog
        ${safeForwardedHeaders config.ports.https}
        ${routeActions "https"}
        http-request return status 404 content-type text/plain string 'not found' unless { var(txn.route_matched) -m bool }
        ${routeBackends "https"}
      '';

      ingress-tls-alt-http = lib.mkAfter ''
        mode http
        bind 127.0.0.1:18444 accept-proxy ssl crt ${certDirectory}/haproxy.pem alpn h2,http/1.1
        option httplog
        ${safeForwardedHeaders config.environment.altHTTPS}
        ${routeActions "https-alt"}
        http-request return status 404 content-type text/plain string 'not found' unless { var(txn.route_matched) -m bool }
        ${routeBackends "https-alt"}
      '';

      ingress-quic-443 = lib.mkAfter ''
        mode http
        bind quic4@:${toString config.ports.https} ssl crt ${certDirectory}/haproxy.pem alpn h3
        bind quic6@[::]:${toString config.ports.https} ssl crt ${certDirectory}/haproxy.pem alpn h3
        option httplog
        ${safeForwardedHeaders config.ports.https}
        ${routeActions "https"}
        http-request return status 404 content-type text/plain string 'not found' unless { var(txn.route_matched) -m bool }
        ${routeBackends "https"}
      '';

      ingress-quic-alt = lib.mkAfter ''
        mode http
        bind quic4@:${toString config.environment.altHTTPS} ssl crt ${certDirectory}/haproxy.pem alpn h3
        bind quic6@[::]:${toString config.environment.altHTTPS} ssl crt ${certDirectory}/haproxy.pem alpn h3
        option httplog
        ${safeForwardedHeaders config.environment.altHTTPS}
        ${routeActions "https-alt"}
        http-request return status 404 content-type text/plain string 'not found' unless { var(txn.route_matched) -m bool }
        ${routeBackends "https-alt"}
      '';
    }
    // (lib.mapAttrs'
      (
        name: proxy:
        let
          entryPoint = if proxy.entryPoints == [ ] then "https" else builtins.head proxy.entryPoints;
        in
        lib.nameValuePair "tcp_${routeName name}" (tcpFrontend name proxy entryPoint)
      )
      (
        lib.filterAttrs (
          _: proxy:
          !proxy.passthrough
          &&
            proxy.entryPoints != [
              "https"
              "https-alt"
              "http"
            ]
        ) cfg.tcpProxies
      )
    )
    // lib.optionalAttrs (config.networking.hostName == "cu") {
      ssh-cu-50560 = ''
        mode tcp
        bind [::]:${toString config.ports.cu-ssh-forward} v4v6
        default_backend ssh-ingress
      '';
    };

    services.haproxy.backends =
      (lib.mapAttrs' (
        name: value:
        lib.nameValuePair "route_${routeName name}" (backendConfig {
          inherit name value;
        })
      ) (lib.filterAttrs (_: proxy: proxy.target != null) cfg.proxies))
      // {
        ingress-tls-backend = lib.mkAfter ''
          mode tcp
          server local 127.0.0.1:18443 send-proxy-v2
        '';
        ingress-tls-alt-backend = lib.mkAfter ''
          mode tcp
          server local 127.0.0.1:18444 send-proxy-v2
        '';
        ssh-ingress = lib.mkAfter ''
          mode tcp
          server local 127.0.0.1:${toString config.ports.ssh} init-addr libc,none
        '';
      }
      // (lib.mapAttrs'
        (
          name: entryPoint:
          lib.nameValuePair "ingress-custom-${routeName name}" ''
            mode http
            bind ${entryPoint.address}${lib.optionalString entryPoint.tls " ssl crt ${certDirectory}/haproxy.pem"}${
              lib.optionalString (entryPoint.alpn != [ ]) " alpn ${lib.concatStringsSep "," entryPoint.alpn}"
            }
            option httplog
            ${if entryPoint.tls then safeForwardedHeaders null else "option forwardfor"}
            ${routeActions name}
            http-request return status 404 content-type text/plain string 'not found' unless { var(txn.route_matched) -m bool }
            ${routeBackends name}
          ''
        )
        (
          lib.filterAttrs (
            name: _:
            !builtins.elem name [
              "http"
              "https"
              "https-alt"
            ]
          ) cfg.entryPoints
        )
      )
      // (lib.mapAttrs' (
        name: proxy: lib.nameValuePair "tcp_${routeName name}_backend" (tcpBackend name proxy)
      ) (lib.filterAttrs (_: proxy: !proxy.passthrough) cfg.tcpProxies))
      // (lib.mapAttrs' (name: proxy: lib.nameValuePair "tcp_${routeName name}" (tcpBackend name proxy)) (
        lib.filterAttrs (_: proxy: proxy.passthrough) cfg.tcpProxies
      ));

    networking.firewall.allowedTCPPorts = [
      config.ports.http
      config.ports.https
      config.environment.altHTTPS
    ]
    ++ map (proxy: tcpEntryPointPort (builtins.head proxy.entryPoints)) (
      builtins.attrValues cfg.tcpProxies
    )
    ++ lib.optional (config.networking.hostName == "cu") config.ports.cu-ssh-forward;
    networking.firewall.allowedUDPPorts = [
      config.ports.https
      config.environment.altHTTPS
    ];

    security.acme.certs.main = {
      extraDomainNames = acmeExtraDomains;
      inherit (cfg) group;
      postRun = lib.mkAfter certificateBundleCommand;
      reloadServices = [ "haproxy.service" ];
    };
    users.users.acme.extraGroups = lib.mkAfter [ cfg.group ];

    systemd.services.haproxy = {
      requires = [ "acme-main.service" ] ++ lib.optional authEnabled "haproxy-auth-config.service";
      after = [ "acme-main.service" ] ++ lib.optional authEnabled "haproxy-auth-config.service";
    }
    // lib.optionalAttrs authEnabled {
      serviceConfig.ExecStart = lib.mkForce "/run/haproxy/haproxy -Ws -f /etc/haproxy.cfg -f /run/haproxy-auth/auth.cfg -p /run/haproxy/haproxy.pid";
    };

    systemd.services.acme-main.postStart = lib.mkAfter certificateBundleCommand;
    systemd.services.acme-order-renew-main.environment.LEGO_HTTP_TIMEOUT = "30";
    systemd.services.acme-order-renew-main.serviceConfig.TimeoutStartSec = lib.mkDefault "3min";

    sops.secrets."traefik/TRAEFIK_AUTH" = lib.mkIf authEnabled {
      sopsFile = config.sops-file.namespace "traefik";
      owner = cfg.user;
      inherit (cfg) group;
      mode = "0400";
      restartUnits = [
        "haproxy-auth-config.service"
        "haproxy.service"
      ];
    };

    systemd.services.haproxy-auth-config = lib.mkIf authEnabled {
      description = "Generate runtime HAProxy userlist from the encrypted auth file";
      before = [ "haproxy.service" ];
      requires = [
        "sops-install-secrets.service"
        "acme-main.service"
      ];
      after = [
        "sops-install-secrets.service"
        "acme-main.service"
      ];
      requiredBy = [ "haproxy.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = cfg.user;
        Group = cfg.group;
        RuntimeDirectory = "haproxy-auth";
        RuntimeDirectoryMode = "0700";
        ExecStart = lib.escapeShellArgs [
          authConfigScript
          config.sops.secrets."traefik/TRAEFIK_AUTH".path
          "/etc/haproxy.cfg"
          "/run/haproxy-auth/auth.cfg"
        ];
      };
    };

    assertions = [
      {
        assertion = lib.all (proxy: proxy.target != null || proxy.service != null) (
          builtins.attrValues cfg.proxies
        );
        message = "Each HAProxy proxy must define a target URL or an internal service marker.";
      }
    ];
  };
}
