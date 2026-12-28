{ fra0Pkgs, ... }:
let
  runCommand = builtins.getAttr "runCommand" fra0Pkgs;
  pkgs = fra0Pkgs;
in
{
  project-secrets-check =
    runCommand "project-secrets-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.sops
          pkgs.age
          pkgs.openssl
        ];
        PROJECT_SECRETS_SCRIPT = ../../nixos/modules/services/cdn/scripts/project-secrets.py;
        PROJECT_SECRETS_ROOT = ../..;
      }
      ''
        export PYTHONDONTWRITEBYTECODE=1
        python3 -B "$PROJECT_SECRETS_SCRIPT" catalog >/dev/null
        python3 -B ${../cdn/project-secrets-test.py}
        touch "$out"
      '';
}
