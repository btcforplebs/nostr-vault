# The whole box in one package, laid out for the NixOS module (nix/module.nix):
#   bin/havend, bin/haven-engine, bin/nv-mesh
#   bin/nostr-vault-setup         only --pair, --devices and --unpair: the settings are the NixOS module's
#   libexec/nostr-vault/prepare   linux/native/lib/prepare, the root step that sets up the data dir
#   share/nostr-vault/web         the web app havend serves
{
  lib,
  runCommand,
  writeShellScript,
  makeWrapper,
  coreutils,
  findutils,
  getent,
  havend,
  nv-mesh,
  web,
  src,
  version,
}:

let
  # The .deb's options that ask the running vault, and nothing else of it: it reads and changes no setting.
  setup = writeShellScript "nostr-vault-setup" ''
    die() { printf 'nostr-vault-setup: %s\n' "$*" >&2; exit 1; }
    case "''${1:-}" in
      --pair) set -- pair ;;
      --devices) set -- devices ;;
      --unpair) [ -n "''${2:-}" ] || die "--unpair needs the device's npub (--devices shows them)"; set -- unpair "$2" ;;
      *) die "on NixOS the settings are services.nostr-vault in your configuration; here: --pair, --devices, --unpair <npub>" ;;
    esac
    [ "$(${coreutils}/bin/id -u)" = 0 ] || die "run as root (sudo nostr-vault-setup …)"
    exec ${havend}/bin/havend "$@"
  '';
in
runCommand "nostr-vault-${version}"
  {
    inherit version;
    nativeBuildInputs = [ makeWrapper ];
    passthru = { inherit havend nv-mesh web; };
    meta = {
      description = "Nostr Vault for a Linux box: the vault (havend), its mesh (nv-mesh) and web app";
      homepage = "https://github.com/btcforplebs/nostr-vault";
      license = lib.licenses.mit;
      platforms = lib.platforms.linux;
      mainProgram = "havend";
    };
  }
  ''
    mkdir -p $out/bin $out/libexec/nostr-vault $out/share/nostr-vault
    ln -s ${havend}/bin/havend ${havend}/bin/haven-engine ${nv-mesh}/bin/nv-mesh $out/bin/
    ln -s ${setup} $out/bin/nostr-vault-setup
    ln -s ${web}/share/nostr-vault/web $out/share/nostr-vault/web
    # prepare is plain sh and reads the users from the passwd db (id, getent), as on Debian.
    install -m 755 ${src}/linux/native/lib/prepare $out/libexec/nostr-vault/.prepare-wrapped
    patchShebangs $out/libexec/nostr-vault/.prepare-wrapped
    makeWrapper $out/libexec/nostr-vault/.prepare-wrapped $out/libexec/nostr-vault/prepare \
      --set PATH ${
        lib.makeBinPath [
          coreutils
          findutils
          getent
        ]
      }
  ''
