{
  ...
}:
{
  nix.settings = {
    # Retain retries while keeping connection concurrency modest so connect-timeout = 2
    # can recover from proxy TLS handshake jitter via HTTP/2 reuse instead of banning caches.
    download-attempts = 8;

    substituters = [
      # Keep Lix cache lower priority than upstream NixOS (40), Cachix/Lantian (41), and CUDA (50).
      "https://cache.lix.systems?priority=80"
      "https://nix-community.cachix.org"
      "https://cache.dora.im?priority=100"
    ];
    max-substitution-jobs = 16;
    http-connections = 8;
    trusted-public-keys = [
      "cache.lix.systems:aBnZUw8zA7H35Cz2RyKFVs3H4PlGTLawyY5KRbvJR8o="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "cache.dora.im:nKFQ0OlJFn2vgvnFkP2yps+ju5NypzeojrmbHEGzZ64="
    ];
  };
}
