# nv-mesh: the FIPS mesh engine the Mac app runs (fips-v2-android, lib nvfips), as its own process next to havend.
# Same sources as linux/mesh/Dockerfile: linux/mesh, fips-v2-android, web-relay-vault,
# third_party/nvpn-fips-tcp and fips-v2/src/stack.rs.
# fips links nftables (rustables, through bindgen) and BlueZ over D-Bus (bluer).
{
  lib,
  rustPlatform,
  pkg-config,
  libnftnl,
  libmnl,
  dbus,
  src,
  version,
}:

rustPlatform.buildRustPackage {
  pname = "nv-mesh";
  inherit version src;

  cargoRoot = "linux/mesh";
  buildAndTestSubdir = "linux/mesh";
  cargoLock = {
    lockFile = ../../linux/mesh/Cargo.lock;
    outputHashes = {
      # btcforplebs/fips at 1db5cbc8 (nv/master 22897aa7 + NV patch K, reset_session): the same rev fips-v2-android and web-relay-vault pin.
      # One hash covers both crates of that repo (fips-mesh, fips-core).
      "fips-mesh-0.6.0-dev" = "sha256-pYIwKFcEWCN96Y9+z+fVWBJCn1wakZfA24j3APWNgIw=";
    };
  };

  nativeBuildInputs = [
    pkg-config
    rustPlatform.bindgenHook
  ];
  buildInputs = [
    libnftnl
    libmnl
    dbus
  ];

  # The unit tests make keys in the temp dir; the one that needs root to chown returns early in the sandbox.
  doCheck = true;

  meta = {
    description = "Nostr Vault mesh (FIPS) for a Linux box; runs as its own user, refuses root";
    homepage = "https://github.com/btcforplebs/nostr-vault/tree/master/linux/mesh";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "nv-mesh";
  };
}
