{ lib }:
let
  control = "fra0";
  origin = {
    name = control;
    ipv4 = "94.249.174.75";
    ipv6 = "2a0e:6a80:3:b60::";
  };
  services = {
    jellyfin = control;
    zone = control;
    alist = control;
    office = control;
    code = control;
    monitor = control;
    cloud = control;
    m = control;
    mcp = control;
    s = control;
    bot = control;
    napcat = control;
  };
  # Public ingress/egress addresses, not the private or DN42 interfaces.
  edges = {
    hkg0 = {
      shared = true;
      weight = 2;
      ipv4 = "154.51.28.186";
      ipv6 = null;
    };
    hkg5 = {
      shared = true;
      weight = 1;
      ipv4 = "216.23.94.148";
      ipv6 = "2401:2660:2:93::a";
    };
    lax0 = {
      shared = false;
      weight = 4;
      ipv4 = "68.164.14.193";
      ipv6 = "2602:f32b:2:35ff:8941:ad70:d779:1d11";
    };
    fra1 = {
      shared = false;
      weight = 1;
      ipv4 = "213.145.82.205";
      ipv6 = "2a12:6e40:eff7:36::a";
    };
    sjc0 = {
      shared = true;
      weight = 8;
      ipv4 = "45.143.130.230";
      ipv6 = "2604:a840:101:2d9::a";
    };
    sjc1 = {
      shared = false;
      weight = 4;
      ipv4 = "107.148.211.96";
      ipv6 = null;
    };
    sjc2 = {
      shared = false;
      weight = 2;
      ipv4 = "204.202.1.141";
      ipv6 = null;
    };
    tyo0 = {
      shared = false;
      weight = 1;
      ipv4 = "45.66.130.158";
      ipv6 = null;
    };
    tyo1 = {
      shared = false;
      weight = 1;
      ipv4 = "13.141.79.159";
      ipv6 = "2a12:4041:7:1dd::a";
    };
  };
in
assert origin.name == control && !(edges ? ${control});
assert services ? m && lib.all (name: name == control) (lib.attrValues services);
assert lib.all (edge: builtins.isInt edge.weight && edge.weight >= 1) (lib.attrValues edges);
{
  inherit
    control
    origin
    services
    edges
    ;
}
