# TinyASR Nix package

Standalone Nix flake packaging the TinyASR Rust/C library and its runtime model
assets. The Wayland dictation launcher, notifications, Rofi UI, and Mango
integration remain in the consuming NixOS configuration.

## Outputs

```sh
nix build .#tinyasr
nix build .#models
```

`tinyasr` installs:

- `lib/libtinyasr.so`
- `include/tinyasr/tinyasr.h`
- `include/tinyasr/tinylid.h`

`models` installs the decompressed English/multilingual, Vietnamese, VAD, and
language-identification assets consumed by the dictation launcher.

The package is currently provided for `x86_64-linux`. The scheduled updater
follows the upstream GitHub default branch and refreshes the TinyASR source
revision/hash, Cargo lockfile, model downloads, and model hashes.
