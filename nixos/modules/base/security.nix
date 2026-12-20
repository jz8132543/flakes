{ config, lib, ... }:
{
  # security.protectKernelImage = true;
  # security.sudo = {
  #   enable = true;
  #   # execWheelOnly = true;
  # };
  # security.sudo-rs = {
  #   enable = true;
  #   execWheelOnly = true;
  #   wheelNeedsPassword = false;
  # };
  # security.pki.certificateFiles = ["${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"];
  security.polkit.enable = true;
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if ((action.id == "org.freedesktop.udisks2.filesystem-mount-system" ||
           action.id == "org.freedesktop.udisks2.filesystem-mount" ||
           action.id == "org.freedesktop.udisks2.filesystem-mount-other-seat") &&
          subject.isInGroup("wheel")) {
        return polkit.Result.YES;
      }
    });
  '';
  services.qemuGuest.enable = lib.mkForce (config.networking.hostName == "tyo1");
  boot.blacklistedKernelModules = [
    "virtio_balloon" # 用于 KVM/QEMU
    "vmw_balloon" # 用于 VMware
    "hv_balloon" # 用于 Hyper-V
    "xen_balloon" # 用于 Xen
  ];
}
