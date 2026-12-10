# HydroSpace: Nix flake (Apple Silicon). See dev-docs/hydrospace-nix-release.md
{
  description = "HydroSpace: an i3-like tiling window manager for macOS (a fork of AeroSpace)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};
      released = (lib.importJSON ./nix/release.json).url != null;
      hmModule = import ./nix/hm-module.nix;
    in
    {
      # Empty until the first release (nix/release.json is filled by the bump PR of .github/workflows/release.yml)
      packages.${system} = lib.optionalAttrs released rec {
        hydrospace = pkgs.callPackage ./nix/package.nix { };
        default = hydrospace;
      };

      overlays.default = final: _prev: { hydrospace = final.callPackage ./nix/package.nix { }; };

      homeModules.default = hmModule;
      homeManagerModules.default = hmModule; # The older name of the output

      formatter.${system} = pkgs.nixfmt;

      checks.${system} = import ./nix/checks.nix { inherit pkgs hmModule; } // self.packages.${system};
    };
}
