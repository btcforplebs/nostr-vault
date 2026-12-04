# third_party

Source we build from but do not maintain. Each folder is an unmodified copy of a
published release, so a yank or re-publish upstream cannot change our build.

## nvpn-fips-tcp 0.2.5

- What: TCP/FIPS v1, the reliable stream `web-relay-vault` uses to carry NIP-01 to
  the browser relay page (FSP port 7447). Sans-I/O, no dependencies.
- From: crates.io `nvpn-fips-tcp` 0.2.5, `.crate` sha256
  `72bd33cbaff087f666ffdc42373ea8730912895b9e993a0ed9c1d0219005d6a2` (the checksum
  the lockfiles had); upstream `mmalmi/fips-tcp` at `8b684e9e`, `rust/fips-tcp`.
- License: 0BSD.
- Changes: none. The folder is the `.crate` unpacked as is.
- Keep it wire-equal with `@fips/tcp` in `web-relay/` (the 24/24 TS ⇄ Rust interop
  run was 0.2.5). Move both ends in one PR.

Check the copy against crates.io:

```sh
d=$(mktemp -d) && curl -sL https://static.crates.io/crates/nvpn-fips-tcp/nvpn-fips-tcp-0.2.5.crate -o "$d/c" \
  && shasum -a 256 "$d/c" && tar -xzf "$d/c" -C "$d" && diff -r "$d/nvpn-fips-tcp-0.2.5" third_party/nvpn-fips-tcp && echo same
```
