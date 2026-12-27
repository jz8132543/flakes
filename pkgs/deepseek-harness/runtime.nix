{ pkgs, src }:

# Inherit Nixpkgs' profile resolver fix for its Node build (--expose-internals).
pkgs.deepseek-harness.overrideAttrs (
  final: previous: {
    version = "0.3.0-rc.4";
    inherit src;

    pnpmDeps = pkgs.fetchPnpmDeps {
      inherit (final) pname version src;
      pnpm = pkgs.pnpm_11;
      fetcherVersion = 4;
      hash = "sha256-oevol6kvPwPsUuzVAzCaDhCf92OFB+hgJVa/0a/0GBg=";
    };

    preBuild = ''
      export DSH_CLIENT_COMMIT_HASH=${pkgs.lib.escapeShellArg src.rev}
      export DSH_CLIENT_BUILD_PROFILE=official
    '';

    # --version alone never exercises the profile resolver.
    installCheckPhase = previous.installCheckPhase + ''
      export DSH_HOME="$TMPDIR/dsh-home" DSH_TELEMETRY_DISABLED=1
      timeout 60s "$out/bin/dsh" web --help > "$TMPDIR/dsh-web-help"
      grep -Fq -- '--port' "$TMPDIR/dsh-web-help"
    '';
  }
)
