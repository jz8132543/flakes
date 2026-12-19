{ pkgs, configurations }:
let
  inherit (pkgs) lib;
  cu = configurations.cu.config;
  fra0 = configurations.fra0.config;
  relayTable = cu.networking.nftables.tables.rustdesk-ports;
  centralTables = lib.filterAttrs (
    name: _:
    builtins.elem name [
      "cortendesk-signal"
      "cortendesk-central"
    ]
  ) fra0.networking.nftables.tables;
  # Copy only evaluated production rules, never a host's services or closure.
  tables = lib.mapAttrs (_: table: { inherit (table) family content; }) (
    centralTables // { rustdesk-ports = relayTable; }
  );
  relayPort = cu.ports.rustdesk-relay;
  relayWsPort = cu.ports.rustdesk-relay-ws;
  signalPort = fra0.ports.rustdesk-signal;
  signalWsPort = fra0.ports.rustdesk-signal-ws;
  apiPort = fra0.ports.rustdesk-api;
  hasSignal = centralTables ? cortendesk-signal;
  hasCentral = centralTables ? cortendesk-central;
  guardedPorts = [
    relayPort
    relayWsPort
  ]
  ++ lib.optionals hasSignal [
    (signalPort - 1)
    signalPort
    signalWsPort
  ]
  ++ lib.optionals hasCentral [
    apiPort
    9000
  ];
  tcpPorts = lib.unique (
    [
      relayPort
      relayWsPort
      22
      50560
      50566
      50569
      179
    ]
    ++ lib.optionals hasSignal [
      (signalPort - 1)
      signalPort
      signalWsPort
    ]
    ++ lib.optionals hasCentral [
      apiPort
      9000
    ]
  );
  udpPorts = [
    50565
    500
    4500
  ]
  ++ lib.optional hasSignal signalPort;
  sockets = pkgs.writeText "cortendesk-network-sockets.py" ''
    import argparse
    import errno
    import json
    import selectors
    import socket

    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["serve", "probe"])
    parser.add_argument("--host")
    parser.add_argument("--port", type=int)
    parser.add_argument("--listener-port", type=int)
    parser.add_argument("--peer")
    parser.add_argument("--udp", action="store_true")
    parser.add_argument("--blocked", action="store_true")
    args = parser.parse_args()

    if args.mode == "serve":
        selector = selectors.DefaultSelector()
        for family, address in [(socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::")]:
            for transport, ports in [
                (socket.SOCK_STREAM, ${builtins.toJSON tcpPorts}),
                (socket.SOCK_DGRAM, ${builtins.toJSON udpPorts}),
            ]:
                for port in ports:
                    listener = socket.socket(family, transport)
                    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                    if family == socket.AF_INET6:
                        listener.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
                    listener.bind((address, port))
                    if transport == socket.SOCK_STREAM:
                        listener.listen(16)
                    selector.register(listener, selectors.EVENT_READ, transport)
        print("All socket fixtures listening", flush=True)
        while True:
            for key, _ in selector.select():
                listener = key.fileobj
                if key.data == socket.SOCK_STREAM:
                    connection, peer = listener.accept()
                    with connection:
                        connection.settimeout(3)
                        payload = connection.recv(1024)
                        response = {
                            "peer": peer[0],
                            "port": connection.getsockname()[1],
                            "payload": payload.decode("ascii"),
                        }
                        connection.sendall(json.dumps(response).encode("ascii"))
                else:
                    payload, peer = listener.recvfrom(1024)
                    response = {
                        "peer": peer[0],
                        "port": listener.getsockname()[1],
                        "payload": payload.decode("ascii"),
                    }
                    listener.sendto(json.dumps(response).encode("ascii"), peer)
    else:
        family = socket.AF_INET6 if ":" in args.host else socket.AF_INET
        transport = socket.SOCK_DGRAM if args.udp else socket.SOCK_STREAM
        with socket.socket(family, transport) as connection:
            connection.settimeout(3)
            try:
                connection.connect((args.host, args.port))
            except OSError as error:
                if not args.blocked or not (
                    error.errno in (errno.ECONNREFUSED, errno.ETIMEDOUT)
                    or isinstance(error, TimeoutError)
                ):
                    raise
                print("Direct connection blocked:", args.host, args.port)
            else:
                if args.blocked and args.udp:
                    connection.send(b"blocked")
                    try:
                        connection.recv(4096)
                    except (TimeoutError, ConnectionRefusedError):
                        raise SystemExit(0)
                assert not args.blocked, f"Direct connection unexpectedly accepted: {args.host}:{args.port}"
                payload = f"cortendesk-network:{args.port}:{args.udp}".encode("ascii")
                connection.sendall(payload)
                if args.udp:
                    data = connection.recv(4096)
                else:
                    chunks = []
                    while True:
                        chunk = connection.recv(4096)
                        if not chunk:
                            break
                        chunks.append(chunk)
                    data = b"".join(chunks)
                response = json.loads(data)
                assert response == {
                    "peer": args.peer,
                    "port": args.listener_port or args.port,
                    "payload": payload.decode("ascii"),
                }, response
                print(json.dumps(response))
  '';
in
assert lib.assertMsg (
  hasSignal && hasCentral && relayPort == 21117 && relayWsPort == 21119
) "CortenDesk network regression requires both hosts' backend guards";
pkgs.testers.runNixOSTest {
  name = "cortendesk-network";

  defaults = {
    networking.useDHCP = false;
    networking.nftables.enable = true;
    environment.systemPackages = [
      pkgs.python3
      pkgs.nftables
    ];
    virtualisation.memorySize = 512;
    virtualisation.vlans = [ 1 ];
  };

  nodes = {
    server = {
      networking.interfaces.eth1 = {
        ipv4.addresses = lib.mkForce [
          {
            address = "192.168.1.1";
            prefixLength = 24;
          }
          {
            address = "172.20.0.1";
            prefixLength = 24;
          }
        ];
        ipv6.addresses = [
          {
            address = "fd42:c0de::1";
            prefixLength = 64;
          }
          {
            address = "fd42:4242::1";
            prefixLength = 64;
          }
        ];
      };
      networking.nftables.tables = tables;
      networking.firewall = {
        # Deliberately permit even internal ports: rejection must come from the
        # owning production guard, not from an otherwise closed test firewall.
        allowedTCPPorts = tcpPorts;
        allowedUDPPorts = udpPorts;
      };
      systemd.services.socket-fixtures = {
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 ${sockets} serve";
      };
    };
    client.networking.interfaces.eth1 = {
      ipv4.addresses = lib.mkForce [
        {
          address = "192.168.1.2";
          prefixLength = 24;
        }
        {
          address = "172.20.0.2";
          prefixLength = 24;
        }
      ];
      ipv6.addresses = [
        {
          address = "fd42:c0de::2";
          prefixLength = 64;
        }
        {
          address = "fd42:4242::2";
          prefixLength = 64;
        }
      ];
    };
  };

  testScript = ''
    import shlex

    start_all()
    server.wait_for_unit("nftables.service")
    server.wait_for_unit("socket-fixtures.service")
    client.wait_for_unit("network.target")
    server.wait_until_succeeds("journalctl -u socket-fixtures.service --no-pager | grep -F 'All socket fixtures listening'")
    server.wait_until_succeeds("ip -6 addr show dev eth1 | grep -F 'fd42:c0de::1/64'")
    client.wait_until_succeeds("ip -6 addr show dev eth1 | grep -F 'fd42:c0de::2/64'")

    def probe(machine, host, port, peer=None, listener_port=None, udp=False, blocked=False):
        command = ["python3", "${sockets}", "probe", "--host", host, "--port", str(port)]
        if peer:
            command += ["--peer", peer]
        if listener_port:
            command += ["--listener-port", str(listener_port)]
        if udp:
            command += ["--udp"]
        if blocked:
            command += ["--blocked"]
        machine.succeed(shlex.join(command))

    with subtest("real production tables loaded"):
        for family, name in ${
          builtins.toJSON (
            lib.mapAttrsToList (name: table: [
              table.family
              name
            ]) tables
          )
        }:
            server.succeed(f"nft list table {family} {name}")

    with subtest("live internal listeners are accessible over loopback only"):
        for host in ["127.0.0.1", "::1"]:
            for port in ${builtins.toJSON guardedPorts}:
                probe(server, host, port, peer=host)

    for host, peer in [("192.168.1.1", "192.168.1.2"), ("fd42:c0de::1", "fd42:c0de::2")]:
        with subtest(f"shared TLS SNI listener and alternate HTTPS stay reachable {host}"):
            probe(client, host, 50566, peer=peer)
            probe(client, host, 50569, peer=peer)
        with subtest(f"direct internal access rejected despite firewall allow {host}"):
            for port in ${builtins.toJSON guardedPorts}:
                probe(client, host, port, blocked=True)
        with subtest(f"management and peer-relay ports unchanged {host}"):
            for port in [22, 50560]:
                probe(client, host, port, peer=peer)
            probe(client, host, 50565, peer=peer, udp=True)
        with subtest(f"native signal UDP is loopback only {host}"):
            probe(server, "127.0.0.1", ${toString signalPort}, peer="127.0.0.1", udp=True)
            probe(client, host, ${toString signalPort}, udp=True, blocked=True)

    with subtest("DN42 destinations and BGP/IKE ports are not redirected"):
        for host, peer in [("172.20.0.1", "172.20.0.2"), ("fd42:4242::1", "fd42:4242::2")]:
            probe(client, host, 179, peer=peer)
            for port in [500, 4500]:
                probe(client, host, port, peer=peer, udp=True)
  '';
}
