{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  zstd,
  sqlite,
  cmake,
  git,
  llvmPackages,
  perl,
  stdenv,
}:
let
  version = "0.30.0";
  src = fetchFromGitHub {
    owner = "meow-rs";
    repo = "meow-rs";
    rev = "v${version}";
    hash = "sha256-kdA/i7mKakWfghY3+Ed9Qdnsy+Je3jyRY3AspQ1MwHU=";
  };
in
rustPlatform.buildRustPackage {
  pname = "meow";
  inherit version src;
  cargoLock.lockFile = "${src}/Cargo.lock";

  nativeBuildInputs = [
    cmake
    git
    llvmPackages.libclang
    perl
    pkg-config
  ];
  buildInputs = [
    sqlite
    zstd
  ];

  LIBCLANG_PATH = "${llvmPackages.libclang.lib}/lib";
  BINDGEN_EXTRA_CLANG_ARGS = "-I${stdenv.cc.libc.dev}/include";

  cargoBuildFlags = [
    "--package"
    "meow-app"
  ];
  cargoTestFlags = [
    "--package"
    "meow-app"
  ];

  doCheck = false;

  meta = {
    description = "High-performance Rust implementation of the Mihomo proxy kernel";
    homepage = "https://github.com/meow-rs/meow-rs";
    license = lib.licenses.mit;
    mainProgram = "meow";
    platforms = lib.platforms.linux;
  };
}
