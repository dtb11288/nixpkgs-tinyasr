{
  description = "Standalone Nix flake packaging TinyASR and its model assets";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }:
    let
      systems = [ "x86_64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in {
      packages = forAllSystems (system:
        let
          packages = nixpkgs.legacyPackages.${system}.callPackage ./nix/package.nix { };
        in {
          default = packages.tinyasr;
          inherit (packages) tinyasr models;
        });
    };
}
