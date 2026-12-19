{ pkgs }:
let
  # Reviewed 2026-12-13: /repos/rustdesk/rustdesk/releases/latest is stable 1.5.5,
  # commit c8fcee54fa301850cbe22190e0c2dc38ba4f67bf. Its libs/hbb_common gitlink
  # is 4aa4ed... (not master). Keep 1.5.0 as the migration's historical baseline.
  # Flat archive SHA256 values obtained with nix-prefetch-url on these exact URLs.
  releases = [
    {
      version = "1.5.0";
      revision = "229b904508364c8997aad0fb5af57effac859f60";
      sha256 = "0mh303p1zs6g4yyj611aj79k319vsrkcjcvqb82pzayk54jcn0j9";
      globalPort = false;
    }
    {
      version = "1.5.5";
      revision = "4aa4ed26519b15ede45ca3fa5b955c687b4cd3ae";
      sha256 = "03a6apx1w5vaqh9dhcl12pm8acywygl12ln8wxa952sw5bqgv1xp";
      globalPort = true;
    }
  ];
  sources = map (
    release:
    release
    // {
      source = pkgs.fetchurl {
        url = "https://codeload.github.com/rustdesk/hbb_common/tar.gz/${release.revision}";
        inherit (release) sha256;
      };
    }
  ) releases;
  harness = pkgs.writeText "cortendesk-client-ws-harness.rs" ''
    // Function-level regression, NOT a full RustDesk client build or end-to-end
    // connection test. Config/use_ws are in-memory mocks; no UI, TOML, TLS,
    // DNS, authentication, server pairing or session negotiation is exercised.
    use std::{cell::RefCell, collections::BTreeMap, sync::RwLock, time::Duration};
    const RENDEZVOUS_PORT: i32 = 21116;
    const RELAY_PORT: i32 = 21117;
    const OPTION_RELAY_SERVER: &str = "relay-server";
    const OPTION_WEBSOCKET_PORT: &str = "websocket-port";
    static EXE_RENDEZVOUS_SERVER: RwLock<String> = RwLock::new(String::new());
    static PROD_RENDEZVOUS_SERVER: RwLock<String> = RwLock::new(String::new());
    thread_local! {
        static OPTIONS: RefCell<BTreeMap<String, String>> = RefCell::new(BTreeMap::new());
    }
    struct Config;
    impl Config {
        fn get_option(key: &str) -> String {
            OPTIONS.with(|options| options.borrow().get(key).cloned().unwrap_or_default())
        }
        fn set_option(key: &str, value: &str) {
            OPTIONS.with(|options| options.borrow_mut().insert(key.into(), value.into()));
        }
        fn get_rendezvous_server() -> String {
            let custom = Self::get_option("custom-rendezvous-server");
            if custom.is_empty() { "fallback.example.test:21116".into() } else { custom }
        }
    }
    fn use_ws() -> bool { Config::get_option("allow-websocket") == "Y" }
    // Latest's invalid-port warning is irrelevant to URL conversion. Do evaluate
    // the arguments so the extracted function's types are still checked.
    #[macro_export]
    macro_rules! throttled_log {
        ($interval:expr, $level:ident, $($args:tt)*) => {{
            let _ = $interval;
            let _ = format_args!($($args)*);
        }};
    }
    // split_host_port below is extracted verbatim from each pinned source.
    // Upstream is_ip_str/is_ipv6_str use permissive regexes, even accepting
    // invalid IPv6 such as 1:2:3. These stand-ins intentionally cover only the
    // canonical IPv4, bracketed IPv6 and DNS endpoints in this matrix. std's IP
    // parser is equivalent for those inputs, NOT for every upstream regex input
    // (e.g. IPv4 leading zeros or malformed IPv6). No DNS lookup is performed.
    fn is_ipv6_str(endpoint: &str) -> bool {
        endpoint.parse::<std::net::Ipv6Addr>().is_ok()
            || endpoint.parse::<std::net::SocketAddrV6>().is_ok()
    }
    fn is_ip_str(endpoint: &str) -> bool {
        endpoint.parse::<std::net::IpAddr>().is_ok()
            || endpoint.parse::<std::net::SocketAddr>().is_ok()
    }
    include!("upstream.rs");

    fn setup() {
        OPTIONS.with(|options| options.borrow_mut().clear());
        Config::set_option("allow-websocket", "Y");
        Config::set_option("custom-rendezvous-server", "rustdesk.dora.im:21116");
        Config::set_option("relay-server", "cu.dora.im:50566");
        Config::set_option("api-server", "https://rustdesk.dora.im");
    }
    #[test]
    fn domain_endpoints_discard_native_ports_including_cu_50569() {
        setup();
        for (input, expected) in [
            ("rustdesk.dora.im:21116", "wss://rustdesk.dora.im/ws/id"),
            ("fra0.dora.im:21116", "wss://fra0.dora.im/ws/id"),
            ("rustdesk.dora.im:21115", "wss://rustdesk.dora.im/ws/id"),
            ("cu.dora.im:50566", "wss://cu.dora.im/ws/relay"),
            ("cu.dora.im:50569", "wss://cu.dora.im/ws/relay"),
        ] {
            let actual = check_ws(input);
            println!("{input} -> {actual} (implicit TLS port 443)");
            assert_eq!(actual, expected);
        }
        // Deliberate known-NOT-supported expectation, not an ignored failure:
        // typing :50569 in Relay does NOT select WSS on that port.
        assert_ne!(check_ws("cu.dora.im:50569"), "wss://cu.dora.im:50569/ws/relay");
        Config::set_option("relay-server", "cu.dora.im:50569");
        assert_eq!(check_ws("cu.dora.im:50569"), "wss://cu.dora.im/ws/relay");
        Config::set_option("api-server", "http://rustdesk.dora.im");
        assert_eq!(check_ws("cu.dora.im:50566"), "ws://cu.dora.im/ws/relay");
    }
    #[test]
    fn ip_endpoints_use_plain_ws_plus_two_not_tls_or_domain_paths() {
        setup();
        for (input, expected) in [
            ("192.0.2.10:21116", "ws://192.0.2.10:21118"),
            ("192.0.2.10:21115", "ws://192.0.2.10:21118"),
            ("192.0.2.20:50566", "ws://192.0.2.20:50568"),
            ("192.0.2.20:50569", "ws://192.0.2.20:50571"),
            ("[2001:db8::10]:21116", "ws://[2001:db8::10]:21118"),
            ("[2001:db8::20]:50566", "ws://[2001:db8::20]:50568"),
        ] { assert_eq!(check_ws(input), expected); }
    }
    #[test]
    fn explicit_ws_urls_pass_through_without_proving_ui_acceptance() {
        setup();
        for input in [
            "wss://rustdesk.dora.im/ws/id",
            "wss://cu.dora.im:50569/ws/relay",
            "ws://192.0.2.20:50569/custom?token=example",
            "wss://[2001:db8::20]:50569/ws/relay",
        ] {
            assert!(is_ws_endpoint(input));
            assert_eq!(check_ws(input), input);
        }
        assert!(!is_ws_endpoint("cu.dora.im:50569"));
        assert!(!is_ws_endpoint("https://cu.dora.im:50569/ws/relay"));
        assert_eq!(check_ws(""), "");
        Config::set_option("allow-websocket", "");
        assert_eq!(check_ws("cu.dora.im:50566"), "cu.dora.im:50566");
    }
    #[test]
    fn split_helper_and_custom_id_port_classification() {
        setup();
        assert_eq!(split_host_port("cu.dora.im:50566"), Some(("cu.dora.im".into(), 50566)));
        assert_eq!(split_host_port("[2001:db8::1]:50566"), Some(("[2001:db8::1]".into(), 50566)));
        assert_eq!(split_host_port("cu.dora.im"), None);
        assert_eq!(split_host_port("cu.dora.im:invalid"), None);
        Config::set_option("custom-rendezvous-server", "fra0.dora.im:23456");
        assert_eq!(check_ws("fra0.dora.im:23456"), "wss://fra0.dora.im/ws/id");
        assert_eq!(check_ws("192.0.2.10:23455"), "ws://192.0.2.10:23458");
        assert_eq!(check_ws("other.example.test:40000"), "wss://other.example.test/ws/relay");
    }
    #[test]
    #[cfg(global_port)]
    fn dora_explicit_relay_survives_port_normalization() {
        setup();
        let relay = "wss://cu.dora.im:50569/ws/relay";
        Config::set_option("relay-server", relay);
        assert_eq!(check_ws(&check_port(relay, RELAY_PORT)), relay);
        assert_eq!(check_ws("rustdesk.dora.im:21116"), "wss://rustdesk.dora.im/ws/id");
    }
    #[test]
    #[cfg(global_port)]
    fn advertised_relay_is_not_a_configured_websocket_host() {
        setup();
        Config::set_option("relay-server", "");
        let id = check_port("rustdesk.dora.im", RENDEZVOUS_PORT);
        assert_eq!(id, "rustdesk.dora.im:21116");
        assert_eq!(check_ws(&id), "wss://rustdesk.dora.im/ws/id");
        assert_eq!(check_ws("cu.dora.im:50566"), "wss://cu.dora.im/ws/relay");
        // Only the configured ID host picks up the override. hbbs supplied cu.
        Config::set_option("websocket-port", "50569");
        assert_eq!(check_ws(&id), "wss://rustdesk.dora.im:50569/ws/id");
        assert_eq!(check_ws("cu.dora.im:50566"), "wss://cu.dora.im/ws/relay");
    }
    #[test]
    fn pinned_release_global_port_behavior() {
        setup();
        Config::set_option("websocket-port", "50569");
        #[cfg(not(global_port))]
        {
            // 1.5.0 does not read this option at all.
            assert_eq!(check_ws("rustdesk.dora.im:21116"), "wss://rustdesk.dora.im/ws/id");
            assert_eq!(check_ws("cu.dora.im:50566"), "wss://cu.dora.im/ws/relay");
        }
        #[cfg(global_port)]
        {
            // 1.5.5 has one global port for own ID and own relay. This cannot
            // encode the required ID:443 plus relay:50569 topology together.
            assert_eq!(check_ws("rustdesk.dora.im:21116"), "wss://rustdesk.dora.im:50569/ws/id");
            assert_eq!(check_ws("cu.dora.im:50566"), "wss://cu.dora.im:50569/ws/relay");
            assert_eq!(check_ws("other.example.test:50566"), "wss://other.example.test/ws/relay");
            Config::set_option("websocket-port", "443");
            assert_eq!(check_ws("rustdesk.dora.im:21116"), "wss://rustdesk.dora.im:443/ws/id");
            assert_eq!(check_ws("cu.dora.im:50566"), "wss://cu.dora.im:443/ws/relay");
            for invalid in ["0", "65536", "invalid"] {
                Config::set_option("websocket-port", invalid);
                assert_eq!(check_ws("cu.dora.im:50566"), "wss://cu.dora.im/ws/relay");
            }
        }
        assert_eq!(check_ws("192.0.2.20:50566"), "ws://192.0.2.20:50568");
        assert_eq!(check_ws("wss://cu.dora.im:50569/ws/relay"), "wss://cu.dora.im:50569/ws/relay");
    }
  '';
in
pkgs.runCommand "cortendesk-client-ws-test"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.rustc
      pkgs.stdenv.cc
    ];
  }
  ''
    ${pkgs.lib.concatMapStringsSep "\n" (release: ''
        mkdir -p ${release.version}
        tar -xzf ${release.source} -C ${release.version} --strip-components=1
        python3 - ${release.version} ${if release.globalPort then "yes" else "no"} <<'PY'
      import pathlib
      import sys

      root = pathlib.Path(sys.argv[1])
      websocket = (root / "src/websocket.rs").read_bytes()
      socket_client = (root / "src/socket_client.rs").read_bytes()
      # Extraction only: preserve the exact function bytes, no replacements,
      # substitutions or patches. A column-zero closing brace ends these pinned
      # top-level functions. The immutable source hash also pins this assumption.
      def extract(source, signature):
          assert source.count(signature) == 1, signature
          start = source.index(signature)
          end = source.index(b"\n}", start) + 2
          return source[start:end] + b"\n"

      functions = [
          extract(socket_client, b"pub fn split_host_port<"),
          extract(websocket, b"pub fn is_ws_endpoint("),
          extract(websocket, b"pub fn check_ws("),
      ]
      if sys.argv[2] == "yes":
          functions.append(extract(socket_client, b"pub fn check_port<"))
          functions.append(extract(websocket, b"fn websocket_port("))
      else:
          # No websocket-port setting in this pinned client's common library,
          # not just an option that happens to be unset in the mocked Config.
          for source in (root / "src").rglob("*.rs"):
              assert b"websocket-port" not in source.read_bytes(), source
              assert b"OPTION_WEBSOCKET_PORT" not in source.read_bytes(), source
      (root / "upstream.rs").write_bytes(b"\n".join(functions))
      PY
        cp ${harness} ${release.version}/harness.rs
        rustc --edition=2021 --test -A dead_code -A unused_imports \
          ${pkgs.lib.optionalString release.globalPort "--cfg global_port"} \
          ${release.version}/harness.rs -o ${release.version}/client-ws-test
        printf '%s\n' 'RustDesk ${release.version}, hbb_common ${release.revision}: function regression only, NOT full-client E2E'
        ${release.version}/client-ws-test --nocapture
    '') sources}
    # Deterministic packet parser tests only. External STUN requires the
    # explicit --network flag and is intentionally NOT a sandbox requirement.
    python3 -B ${./cortendesk-stun-probe.py} --self-test
    touch "$out"
  ''
