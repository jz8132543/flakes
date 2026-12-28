args@{
  protocols ? [ "vless" ],
  ...
}:
{ lib, ... }:
let
  # Keep the common VLESS stack as the default; additional transports are explicit.
  supportedProtocols = [
    "tsubasa"
    "vless"
  ];
  enabled = protocol: builtins.elem protocol protocols;
in
{
  imports =
    lib.optional (protocols != [ ]) ./common.nix
    ++ lib.optional (enabled "vless") (import ./vless.nix (builtins.removeAttrs args [ "protocols" ]))
    ++ lib.optional (enabled "tsubasa") ./tsubasa.nix;

  assertions = [
    {
      assertion = lib.all (protocol: builtins.elem protocol supportedProtocols) protocols;
      message = "services.proxy.settings.protocols only supports: ${lib.concatStringsSep ", " supportedProtocols}";
    }
    {
      assertion = builtins.length (lib.unique protocols) == builtins.length protocols;
      message = "services.proxy.settings.protocols must not contain duplicates";
    }
  ];
}
