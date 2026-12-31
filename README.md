# TinyASR dictation

Standalone Nix flake packaging the TinyASR Rust library, language models, Python
wrapper, and Wayland dictation launcher.

## Usage

```sh
nix run github:dtb11288/nixpkgs-tinyasr
# or
nix build .#default
```

The launcher records from ALSA, detects English/Vietnamese when language is
`auto`, copies the transcript with `wl-copy`, and types it with `wtype` (falling
back to `ydotool`). While recording, Rofi stays open as a two-action overlay:
click **Finish & insert**, click **Discard recording**, press **Enter** on the
selected action, or press **Esc** to cancel. It expects a running Wayland
session, `rofi`, and the `ydotoold` socket at `/run/ydotoold/socket` for the
fallback path.

The package is currently provided for `x86_64-linux`. The pinned TinyASR
revision and model hashes mirror the NixOS overlay snapshot used to create this
project. The scheduled updater follows the upstream GitHub default branch and
refreshes the source, Cargo lockfile, and Hugging Face model hashes; review its
generated diff before relying on an upstream change.

## NixOS integration

The main NixOS flake consumes this repository as `inputs.tinyasr` and exposes
`inputs.tinyasr.packages.${system}.default` as `pkgs.tinyasr-dictation`. After
publishing the repository, update the parent flake lock file.
