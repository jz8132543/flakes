nixosModules: hardware:
let
  inherit (nixosModules)
    cloud
    users
    desktop
    services
    optimize
    ;
in
cloud.all
++ users.tippy.all
++ desktop.all
++ services.networking.dn42.all
++ hardware
++ [
  optimize.network-desktop
  optimize.brutal
  services.traefik
  optimize.dev
  { optimize.brutal.target = "!cn"; }
]
