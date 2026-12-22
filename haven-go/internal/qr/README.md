QR encoder for the Archy setup page (`internal/box/archy_page.go`).

`coding/` and `gf256/` are copied from [rsc.io/qr](https://github.com/rsc/qr) v0.2.0 (BSD, `LICENSE`), with only the import path changed. They are copied, not a module dependency, so the pinned `vendorHash` in `nix/packages/havend.nix` stays valid.
