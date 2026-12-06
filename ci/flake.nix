{
  inputs = {
    nixpkgs_unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs_26_11.url = "github:NixOS/nixpkgs/nixos-26.11";
    nix-darwin_unstable = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs_unstable";
    };
    nix-darwin_26_11 = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs_26_11";
    };
    flake-compat = {
      url = "github:edolstra/flake-compat";
      flake = false;
    };
  };

  outputs =
    inputs:
    let
      inherit (inputs.nixpkgs_unstable) lib;
      testSystem = "aarch64-darwin";
      macosRunners = [
        "macos-15"
        "macos-26"
      ];
      buildOnlyTests = [ "example" ];
      releases = {
        unstable = {
          nixpkgs = inputs.nixpkgs_unstable;
          nix-darwin = inputs.nix-darwin_unstable;
        };
        "26.11" = {
          nixpkgs = inputs.nixpkgs_26_11;
          nix-darwin = inputs.nix-darwin_26_11;
        };
      };
      testNames = builtins.attrNames (
        import ./tests.nix {
          self = null;
          pkgs = null;
          nix-darwin = null;
        }
      );
    in
    {
      makeCi =
        { self, ... }:
        let
          ciTests = lib.listToAttrs (
            lib.mapCartesianProduct
              (
                { test, release }:
                let
                  r = releases.${release};
                in
                lib.nameValuePair "${test}-${release}"
                  (import ./tests.nix {
                    inherit self;
                    inherit (r) nix-darwin;
                    pkgs = r.nixpkgs.legacyPackages.${testSystem};
                  }).${test}
              )
              {
                test = testNames;
                release = builtins.attrNames releases;
              }
          );
          ciScripts = lib.mapAttrs (_: t: t.config.system.build.ci-script) ciTests;
          ciMatrix.include = lib.concatLists (
            lib.mapAttrsToList (
              name: _:
              let
                test = lib.head (lib.splitString "-" name);
                runners = if lib.elem test buildOnlyTests then [ (lib.last macosRunners) ] else macosRunners;
              in
              map (os: {
                inherit name os;
                attr = "ciScripts.\"${name}\"";
              }) runners
            ) ciScripts
          );
        in
        {
          inherit ciTests ciScripts ciMatrix;
          devShells = lib.genAttrs [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ] (
            system:
            let
              pkgs = inputs.nixpkgs_unstable.legacyPackages.${system};
            in
            {
              default = pkgs.mkShell {
                nativeBuildInputs = with pkgs; [
                  nixfmt-tree
                  shellcheck
                  actionlint
                  jq
                  curl
                ];
              };
            }
          );
        };
    };
}
