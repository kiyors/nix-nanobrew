{
  self,
  pkgs,
  nix-darwin,
}:

let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;

  makeTest =
    module:
    nix-darwin.lib.darwinSystem {
      inherit system pkgs;
      modules = [
        self.darwinModules.nix-nanobrew
        module
        (
          {
            pkgs,
            lib,
            config,
            ...
          }:
          {
            options = {
              ci = {
                preScript = lib.mkOption {
                  type = lib.types.lines;
                  default = "";
                };
                script = lib.mkOption {
                  type = lib.types.lines;
                  default = ''
                    sudo rm -f /etc/bashrc /etc/nix/nix.conf /etc/nix/nix.custom.conf
                    sudo "${config.system.build.toplevel}/activate"
                    export PATH=/run/current-system/sw/bin:$PATH
                  '';
                };
                postScript = lib.mkOption {
                  type = lib.types.lines;
                  default = "";
                };
              };
            };
            config = {
              documentation.enable = false;
              system.stateVersion = 6;
              nix-nanobrew = {
                user = lib.mkForce "runner";
              };

              system.build.ci-script = pkgs.writeShellScript "ci-script.sh" ''
                set -euo pipefail
                if [[ -z "''${NIX_NANOBREW_CI:-}" ]]; then
                  >&2 echo "This script can only be run on nix-nanobrew CI."
                  exit 1
                fi
                set -x
                ${config.ci.preScript}
                ${config.ci.script}
                ${config.ci.postScript}
              '';
            };
          }
        )
      ];
    };
in
{
  # Uses the Homebrew that GitHub's macOS runners come with.
  migrate = makeTest (
    { lib, ... }:
    {
      imports = [
        (self + "/examples/migrate.nix")
      ];

      nix-nanobrew = {
        onActivation.failOnError = true;
        extraEnv.HOMEBREW_NO_AUTO_UPDATE = "1";
      };

      ci.preScript = ''
        export HOMEBREW_NO_AUTO_UPDATE=1
        >&2 echo "Installing tree and hiddenbar with Homebrew"
        /opt/homebrew/bin/brew install tree
        /opt/homebrew/bin/brew install --cask hiddenbar
      '';
      ci.postScript = ''
        >&2 echo "Checking that tree moved to nanobrew"
        test -d /opt/nanobrew/prefix/Cellar/tree
        test ! -e /opt/homebrew/Cellar/tree
        /opt/nanobrew/prefix/bin/tree --version

        >&2 echo "Checking that hiddenbar moved to nanobrew"
        test ! -e /opt/homebrew/Caskroom/hiddenbar
        nb list --json | jq -e '.packages[] | select(.kind == "cask" and .name == "hiddenbar")'

        >&2 echo "Checking that Homebrew itself is still there"
        /opt/homebrew/bin/brew --version

        >&2 echo "Checking that self-update is blocked"
        if nb update; then
          >&2 echo "nb update should have been blocked"
          exit 1
        fi
      '';
    }
  );

  packages = makeTest (
    { config, ... }:
    {
      nix-nanobrew = {
        enable = true;
        telemetry = false;
        brews = [ "jq" ];
        onActivation.cleanup = "uninstall";
        onActivation.cleanupCache = true;
        onActivation.failOnError = true;
      };

      ci.postScript = ''
        >&2 echo "Checking that jq was installed"
        /opt/nanobrew/prefix/bin/jq --version

        >&2 echo "Checking that telemetry opt-out is set"
        /bin/zsh -ic 'test "$NANOBREW_NO_TELEMETRY" = "1"'

        >&2 echo "Checking that nanobrew precedes Homebrew on PATH in interactive zsh"
        /bin/zsh -ic '
          nb_pos=''${PATH%%/opt/nanobrew/prefix/bin*}
          hb_pos=''${PATH%%/opt/homebrew/bin*}
          test ''${#nb_pos} -lt ''${#hb_pos}
        '

        >&2 echo "Installing an unlisted formula, then re-activating"
        nb install tree
        sudo "${config.system.build.toplevel}/activate"
        if nb list | grep -q '^tree'; then
          >&2 echo "tree should have been removed"
          exit 1
        fi
        /opt/nanobrew/prefix/bin/jq --version

        >&2 echo "Checking idempotent re-activation"
        sudo "${config.system.build.toplevel}/activate"
        /opt/nanobrew/prefix/bin/jq --version
      '';
    }
  );

  # Builds the documented example without activating it (it installs
  # GUI apps and needs an App Store sign-in).
  example = makeTest (
    { config, lib, ... }:
    {
      imports = [ (self + "/examples/nanobrew.nix") ];
      ci.script = lib.mkForce ''
        >&2 echo "Built ${config.system.build.toplevel}"
      '';
    }
  );
}
