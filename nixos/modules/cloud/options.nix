{
  lib,
  ...
}:
{
  options.utils = {
    disk = lib.mkOption {
      type = lib.types.str;
      default = "/dev/vda";
      description = "disko disk";
    };
  };

  options.cloud.btrfsCompression = lib.mkOption {
    type = lib.types.str;
    default = "zstd:1";
    description = "Compression setting used for Btrfs mount options.";
  };
}
