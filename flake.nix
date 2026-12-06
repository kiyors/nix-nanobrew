{
  description = "nanobrew installation manager for nix-darwin";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Only used by `nanobrew-from-source`.
    zig-overlay = {
      url = "github:mitchellh/zig-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      zig-overlay,
    }:
    let
      inherit (nixpkgs) lib;

      # Intel Macs (x86_64-darwin) are not supported: nixpkgs 26.05 was the
      # last release to support them, and nix-darwin dropped them too.
      # Linux is only supported for the nanobrew package itself.
      supportedSystems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = lib.genAttrs supportedSystems;

      sources = lib.importJSON ./pkgs/nanobrew/sources.json;

      # The Zig release upstream CI used for the pinned nanobrew tag.
      zigFor =
        system:
        zig-overlay.packages.${system}.${sources.zig}
          or (throw "zig-overlay has no Zig ${sources.zig}; update the zig-overlay input");

      mkPackages =
        system:
        import ./pkgs {
          inherit (nixpkgs.legacyPackages.${system}) callPackage;
          zig = zigFor system;
        };

      ci = (import ./ci/flake-compat.nix).makeCi {
        inherit self mkPackages;
      };

      nix-nanobrew-module =
        { pkgs, lib, ... }:
        {
          imports = [ ./modules ];
          nix-nanobrew.package =
            lib.mkOptionDefault
              self.packages.${pkgs.stdenv.hostPlatform.system}.nanobrew;
        };
    in
    {
      # nix-nanobrew is macOS-only (casks, the App Store and nix-darwin
      # activation), so there is no NixOS module. The packages still
      # build for Linux.
      darwinModules = {
        nix-nanobrew = nix-nanobrew-module;
        default = nix-nanobrew-module;
      };

      overlays =
        let
          overlay = _final: prev: mkPackages prev.stdenv.hostPlatform.system;
        in
        {
          nanobrew = overlay;
          default = overlay;
        };

      packages = forAllSystems (
        system:
        let
          pkgs' = mkPackages system;
        in
        pkgs'
        // {
          default = pkgs'.nanobrew;
        }
      );

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      # `nix flake check` runs these (and builds the packages).
      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          inherit (self.packages.${system}) nanobrew;

          formatting = pkgs.runCommandLocal "check-formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
            cd ${self}
            find . -name '*.nix' -print0 | xargs -0 nixfmt --check
            touch $out
          '';

          shellcheck =
            let
              mkScript =
                name:
                let
                  text = ci.ciTests."${name}-unstable".config.nix-nanobrew._activationScriptText;
                in
                pkgs.writeText "setup-nanobrew-${name}.sh" text;
            in
            pkgs.runCommandLocal "check-shellcheck" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
              shellcheck ${self}/scripts/*.sh ${self}/pkgs/nanobrew/nb-wrapper.sh
              shellcheck -s bash ${mkScript "packages"} ${mkScript "migrate"} ${mkScript "example"}
              touch $out
            '';

          actionlint =
            pkgs.runCommandLocal "check-actionlint"
              {
                nativeBuildInputs = [
                  pkgs.actionlint
                  pkgs.shellcheck
                ];
              }
              ''
                cd ${self}
                actionlint .github/workflows/*.yaml
                touch $out
              '';
        }
      );

      inherit (ci)
        devShells
        ciTests
        ciScripts
        ciMatrix
        ;
    };
}
