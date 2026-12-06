{
  description = "nanobrew installation manager for nix-darwin";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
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
      supportedSystems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = lib.genAttrs supportedSystems;
      sources = lib.importJSON ./pkgs/nanobrew/sources.json;

      mkPackages =
        system:
        import ./pkgs {
          inherit (nixpkgs.legacyPackages.${system}) callPackage;
          zig =
            zig-overlay.packages.${system}.${sources.zig}
              or (throw "zig-overlay has no Zig ${sources.zig}; update the zig-overlay input");
        };

      ci = (import ./ci/flake-compat.nix).makeCi { inherit self mkPackages; };
      module =
        { pkgs, lib, ... }:
        {
          imports = [ ./modules ];
          nix-nanobrew.package =
            lib.mkOptionDefault
              self.packages.${pkgs.stdenv.hostPlatform.system}.nanobrew;
        };
      overlay = _final: prev: mkPackages prev.stdenv.hostPlatform.system;
    in
    {
      darwinModules = {
        nix-nanobrew = module;
        default = module;
      };
      overlays = {
        nanobrew = overlay;
        default = overlay;
      };
      packages = forAllSystems (
        system:
        let
          p = mkPackages system;
        in
        p // { default = p.nanobrew; }
      );
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          mkScript =
            name:
            pkgs.writeText "setup-nanobrew-${name}.sh" (
              builtins.unsafeDiscardStringContext
                ci.ciTests."${name}-unstable".config.nix-nanobrew._activationScriptText
            );
        in
        {
          inherit (self.packages.${system}) nanobrew;
          formatting = pkgs.runCommandLocal "check-formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
            find ${self} -name '*.nix' -print0 | xargs -0 nixfmt --check && touch $out
          '';
          shellcheck = pkgs.runCommandLocal "check-shellcheck" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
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
                cd ${self} && actionlint .github/workflows/*.yaml && touch $out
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
