# Only used for development & CI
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

      # nix-darwin tests only run on Apple Silicon: nixpkgs and nix-darwin
      # dropped Intel Macs after 26.05.
      testSystem = "aarch64-darwin";

      # The supported nixpkgs/nix-darwin releases. Keep the newest stable
      # release here; drop a release when it goes out of support.
      releases = {
        "unstable" = {
          nixpkgs = inputs.nixpkgs_unstable;
          nix-darwin = inputs.nix-darwin_unstable;
        };
        "26.11" = {
          nixpkgs = inputs.nixpkgs_26_11;
          nix-darwin = inputs.nix-darwin_26_11;
        };
      };

      # The oldest and newest macOS versions GitHub has Apple Silicon
      # runners for. nixpkgs itself needs macOS 14 or newer.
      macosRunners = [
        "macos-15"
        "macos-26"
      ];

      testNames = builtins.attrNames (
        import ./tests.nix {
          self = null;
          pkgs = null;
          nix-darwin = null;
        }
      );

      # Build-only tests do not depend on the macOS version.
      buildOnlyTests = [ "example" ];

      forAllSystems =
        systems: f: lib.genAttrs systems (system: f inputs.nixpkgs_unstable.legacyPackages.${system});

      makeCi =
        { self, ... }:
        let
          ciTests = lib.listToAttrs (
            lib.mapCartesianProduct
              (
                { test, release }:
                let
                  inputs' = releases.${release};
                  tests = import ./tests.nix {
                    inherit self;
                    inherit (inputs') nix-darwin;
                    pkgs = inputs'.nixpkgs.legacyPackages.${testSystem};
                  };
                in
                lib.nameValuePair "${test}-${release}" tests.${test}
              )
              {
                test = testNames;
                release = builtins.attrNames releases;
              }
          );

          ciScripts = lib.mapAttrs (_: test: test.config.system.build.ci-script) ciTests;

          # GitHub Actions matrix: every test on every macOS runner, except
          # build-only tests, which run once.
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
          devShells = forAllSystems [ "aarch64-darwin" "x86_64-linux" "aarch64-linux" ] (pkgs: {
            default = pkgs.mkShell {
              nativeBuildInputs = with pkgs; [
                nixfmt-tree
                shellcheck
                actionlint
                jq
                curl
              ];
            };
          });
        };
    in
    {
      inherit makeCi;
    };
}
