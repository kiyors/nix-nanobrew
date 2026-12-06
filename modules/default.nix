# nanobrew installation manager for nix-darwin
#
# On activation (as root, after the rest of the system is activated):
#
#   1. `nb init` sets up /opt/nanobrew. This runs only on the first
#      activation and when the nanobrew version changes, tracked by a
#      marker file, so the recursive chown is not repeated every switch.
#   2. With autoMigrate, listed casks installed by Homebrew are moved to
#      nanobrew (Homebrew's copy is removed so nanobrew can install its own).
#   3. Optionally, the package registry is refreshed and packages upgraded.
#   4. Missing `brews` and `casks` are installed with `nb bundle install`.
#      With autoMigrate, Homebrew's copies of listed formulae are then removed.
#   5. `masApps` are installed with `mas`.
#   6. Optionally, formulae and casks not listed are uninstalled.
#   7. Optionally, the download cache is cleaned up (`nb cleanup`).
#
# A failure in steps 2-7 is reported but does not abort the activation.

{
  pkgs,
  lib,
  config,
  options,
  ...
}:
let
  inherit (lib) types;

  cfg = config.nix-nanobrew;
  brews = lib.unique cfg.brews;
  casks = lib.unique cfg.casks;

  # nixpkgs' minimum macOS version (darwinMinVersion).
  minMacosMajor = 14;

  nanobrewRoot = "/opt/nanobrew";
  nanobrewPrefix = "${nanobrewRoot}/prefix";

  # Present once `nb init` has run for the recorded nanobrew version.
  nixMarker = "${nanobrewRoot}/.managed_by_nix_darwin";
  # Homebrew on Apple Silicon. Only used by autoMigrate.
  homebrewPrefix = "/opt/homebrew";
  # Casks nanobrew failed to install during autoMigrate, which stay with
  # Homebrew. Cleared when the nanobrew version changes, to retry them.
  keepInHomebrewFile = "${nanobrewRoot}/.nix-nanobrew-keep-in-homebrew";

  # Mirrors nanobrew's own `isPackageNameSafe`: `name` or `user/tap/name`.
  nameChars = "[A-Za-z0-9@._+-]+";
  packageName = types.strMatching "${nameChars}(/${nameChars}/${nameChars})?";

  # Put the nanobrew bin directory first (moving it if it is already in
  # PATH), so nanobrew's packages win over Homebrew's, which `brew shellenv`
  # also puts first. Runs after other shell init (mkAfter).
  shellInit = ''
    _nb_bin=${nanobrewPrefix}/bin
    PATH=":$PATH:"
    PATH="''${PATH//:$_nb_bin:/:}"
    PATH="''${PATH#:}"
    PATH="''${PATH%:}"
    export PATH="$_nb_bin''${PATH:+:$PATH}"
    unset _nb_bin
    if [ -d "${nanobrewPrefix}/share/man" ]; then
      export MANPATH="${nanobrewPrefix}/share/man:''${MANPATH:-}"
    fi
  '';

  zshShellInit = shellInit + ''
    if [ -d "${nanobrewPrefix}/share/zsh/site-functions" ]; then
      fpath=("${nanobrewPrefix}/share/zsh/site-functions" $fpath)
    fi
  '';

  # Short names of the packages nix-darwin's homebrew module also installs,
  # to warn about packages managed by both.
  shortName = name: lib.last (lib.splitString "/" name);
  homebrewNames =
    kind:
    map (p: shortName (if builtins.isAttrs p then p.name else p)) (config.homebrew.${kind} or [ ]);
  overlap =
    lib.concatMap (kind: lib.intersectLists (homebrewNames kind) (map shortName cfg.${kind}))
      [
        "brews"
        "casks"
      ];

  extraEnvArgs = lib.escapeShellArgs (
    lib.mapAttrsToList (name: value: "${name}=${value}") cfg.extraEnv
  );

  setupNanobrewText = ''
    # shellcheck disable=SC2016,SC2034,SC2043,SC2209
    # No `set -e`: package failures are collected and reported at the end
    # instead of aborting the activation.
    set -uo pipefail

    export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/run/current-system/sw/bin"

    NB=${lib.escapeShellArg "${cfg.package}/bin/nb"}
    JQ=${lib.escapeShellArg (lib.getExe pkgs.jq)}
    ${lib.optionalString (cfg.masApps != { }) ''
      MAS=${lib.escapeShellArg "${cfg.masPackage}/bin/mas"}
    ''}
    BREW=${lib.escapeShellArg "${homebrewPrefix}/bin/brew"}
    NB_USER=${lib.escapeShellArg cfg.user}
    NB_GROUP=${lib.escapeShellArg cfg.group}
    NB_VERSION=${lib.escapeShellArg (cfg.package.version or "unknown")}

    BUNDLE_FILE=""
    trap 'rm -f "''${BUNDLE_FILE:-}"' EXIT

    FAILURES=()
    fail() {
      FAILURES+=("$1")
      >&2 echo "nix-nanobrew: warning: $1"
    }

    if ! NB_UID=$(id -u "$NB_USER" 2>/dev/null); then
      >&2 echo "nix-nanobrew: error: user $NB_USER does not exist"
      exit 1
    fi
    if ! NB_GID=$(dscl . -read "/Groups/$NB_GROUP" PrimaryGroupID 2>/dev/null | awk '{ print $2 }') || [[ -z "$NB_GID" ]]; then
      >&2 echo "nix-nanobrew: error: group $NB_GROUP does not exist"
      exit 1
    fi

    # Run a command as the owning user, with HOME set and extraEnv applied.
    as_user() {
      /usr/bin/sudo -H -u "$NB_USER" -- /usr/bin/env PATH="$PATH" ${extraEnvArgs} "$@"
    }
    nb() {
      as_user "$NB" "$@"
    }
    ${lib.optionalString (cfg.masApps != { }) ''
      # mas installs as root and reads the App Store account of the user it
      # was invoked for through sudo.
      mas_install() {
        SUDO_USER="$NB_USER" SUDO_UID="$NB_UID" SUDO_GID="$NB_GID" "$MAS" "$@"
      }
    ''}

    # nixpkgs needs macOS 14 or newer; fail with a clear message rather
    # than with broken binaries.
    MACOS_MAJOR=$(sw_vers -productVersion | cut -d. -f1)
    if [[ "$MACOS_MAJOR" -lt ${toString minMacosMajor} ]]; then
      >&2 echo "nix-nanobrew: error: macOS ${toString minMacosMajor} or newer is required (this is $(sw_vers -productVersion))"
      exit 1
    fi

    echo "━━━ nanobrew $NB_VERSION ━━━"

    # 1. Initialize /opt/nanobrew
    MARKER_VALUE="$NB_VERSION:$NB_UID:$NB_GID"
    if [[ ! -d "${nanobrewPrefix}/Cellar" ]] || [[ "$(cat "${nixMarker}" 2>/dev/null)" != "$MARKER_VALUE" ]]; then
      echo "Initializing ${nanobrewRoot}..."
      # Without SUDO_USER, `nb init` leaves ownership to us.
      if ! env -u SUDO_USER "$NB" init; then
        >&2 echo "nix-nanobrew: error: nb init failed"
        exit 1
      fi
      chown -R "$NB_UID:$NB_GID" "${nanobrewRoot}"
      rm -f "${keepInHomebrewFile}"
      printf '%s\n' "$MARKER_VALUE" > "${nixMarker}"
    fi

    # nanobrew checks for a new release once a day and tells you to run
    # `nb update`, which cannot work for a binary in the Nix store. It skips
    # the check while this timestamp is in the future.
    as_user /bin/sh -c 'printf 9999999999 > "$1"' sh "${nanobrewRoot}/cache/last_update_check" \
      || fail "could not disable the nanobrew update check"

    ${lib.optionalString (!cfg.telemetry) ''
      nb telemetry off >/dev/null || fail "could not turn off nanobrew telemetry"
    ''}

    # Short names of the casks nanobrew has installed.
    nb_casks() {
      nb list --json 2>/dev/null | "$JQ" -r '.packages[] | select(.kind == "cask") | .name | split("/") | last'
    }

    NB_CASKS_LOADED=0
    NB_CASKS=""

    # 2. Move listed casks from Homebrew to nanobrew
    ${lib.optionalString (cfg.autoMigrate && casks != [ ]) ''
      if [[ -x "$BREW" ]]; then
        if NB_CASKS=$(nb_casks); then
          NB_CASKS_LOADED=1
        else
          NB_CASKS=""
        fi
        for cask in ${lib.escapeShellArgs casks}; do
          short="''${cask##*/}"
          [[ -d "${homebrewPrefix}/Caskroom/$short" ]] || continue
          grep -Fqx -- "$short" <<<"$NB_CASKS" && continue
          if grep -Fqx -- "$short" "${keepInHomebrewFile}" 2>/dev/null; then
            echo "Keeping $cask with Homebrew: nanobrew could not install it (listed in ${keepInHomebrewFile})."
            continue
          fi
          # nanobrew will not overwrite an app another tool installed, so
          # Homebrew's copy goes first (app data is kept: no --zap).
          # Only move a cask nanobrew can install something from: a cask it
          # does not know, or whose artifacts it does not support (for example
          # command wrappers before nanobrew 0.1.217), stays with Homebrew.
          if ! INSTALLABLE=$(nb info --cask --json "$cask" 2>/dev/null \
            | "$JQ" -r '[.packages[0].artifacts[]?.type | select(. != "uninstall")] | length'); then
            fail "not moving $cask from Homebrew: nanobrew does not know this cask"
            continue
          fi
          if [[ "$INSTALLABLE" == "0" ]]; then
            fail "not moving $cask from Homebrew: nanobrew cannot install any of its artifacts"
            continue
          fi
          echo "Moving cask $cask from Homebrew to nanobrew..."
          if ! as_user "$BREW" uninstall --cask "$short"; then
            fail "could not uninstall $cask with Homebrew; it stays with Homebrew"
            continue
          fi
          if nb install --cask "$cask"; then
            NB_CASKS_LOADED=0
          else
            fail "nanobrew could not install $cask; reinstalling it with Homebrew and keeping it there"
            printf '%s\n' "$short" >> "${keepInHomebrewFile}"
            as_user "$BREW" install --cask "$cask" || fail "could not reinstall $cask with Homebrew"
          fi
        done
      fi
    ''}

    # 3. Refresh the registry and upgrade
    ${lib.optionalString cfg.onActivation.autoUpdate ''
      echo "Refreshing the nanobrew registry..."
      nb update-registry || fail "nb update-registry failed"
    ''}
    ${lib.optionalString cfg.onActivation.upgrade ''
      echo "Upgrading formulae and casks..."
      nb upgrade || fail "nb upgrade failed for some packages"
    ''}

    # 4. Install brews and casks
    ${lib.optionalString (brews != [ ] || casks != [ ]) ''
      # Only missing packages go into the bundle, so a no-op activation makes
      # no network requests. Formulae are checked in nanobrew's Cellar (as
      # `nb bundle` does) and casks in its database.
      BUNDLE=""
      for brew in ${lib.escapeShellArgs brews}; do
        [[ -d "${nanobrewPrefix}/Cellar/''${brew##*/}" ]] || BUNDLE+="brew \"$brew\""$'\n'
      done
      if [[ "$NB_CASKS_LOADED" -eq 0 ]]; then
        NB_CASKS=$(nb_casks) || NB_CASKS=""
      fi
      for cask in ${lib.escapeShellArgs casks}; do
        grep -Fqx -- "''${cask##*/}" <<<"$NB_CASKS" && continue
        ${lib.optionalString cfg.autoMigrate ''
          # Could not be moved from Homebrew (reported above); nanobrew
          # would refuse to overwrite Homebrew's app.
          [[ -d "${homebrewPrefix}/Caskroom/''${cask##*/}" ]] && continue
        ''}
        BUNDLE+="cask \"$cask\""$'\n'
      done
      if [[ -n "$BUNDLE" ]]; then
        echo "Installing:"
        printf '%s' "$BUNDLE" | sed 's/^/  /'
        # Names are validated by the module, so quoting them is enough.
        # Activation runs as root, whose temporary directory the user
        # cannot read, so the file goes into nanobrew's own cache.
        BUNDLE_FILE=$(mktemp "${nanobrewRoot}/cache/nix-nanobrew-bundle.XXXXXX")
        printf '%s' "$BUNDLE" > "$BUNDLE_FILE"
        chown "$NB_UID:$NB_GID" "$BUNDLE_FILE"
        chmod 644 "$BUNDLE_FILE"
        nb bundle install "$BUNDLE_FILE" || fail "some brews or casks failed to install"
        rm -f "$BUNDLE_FILE"
        BUNDLE_FILE=""
      else
        echo "All brews and casks are installed."
      fi
    ''}

    ${lib.optionalString (cfg.autoMigrate && brews != [ ]) ''
      # Remove Homebrew's copies of listed formulae that nanobrew now has.
      # Homebrew refuses while other Homebrew formulae still depend on one.
      if [[ -x "$BREW" ]]; then
        MOVED=0
        for brew in ${lib.escapeShellArgs brews}; do
          short="''${brew##*/}"
          [[ -d "${homebrewPrefix}/Cellar/$short" && -d "${nanobrewPrefix}/Cellar/$short" ]] || continue
          echo "Removing Homebrew's copy of $brew (now installed by nanobrew)..."
          if as_user "$BREW" uninstall --formula "$short"; then
            MOVED=$((MOVED + 1))
          else
            fail "could not remove Homebrew's copy of $brew"
          fi
        done
        if [[ "$MOVED" -gt 0 ]]; then
          as_user "$BREW" autoremove || fail "brew autoremove failed"
        fi
      fi
    ''}

    # 5. Install Mac App Store apps
    ${lib.optionalString (cfg.masApps != { }) ''
      echo "Installing Mac App Store apps..."
      # If listing fails, try every app: installing an installed app is a no-op.
      INSTALLED_MAS=$(as_user "$MAS" list 2>/dev/null | awk '{ print $1 }') || true
      ${lib.concatStrings (
        lib.mapAttrsToList (name: id: ''
          if ! grep -Fqx -- ${toString id} <<<"$INSTALLED_MAS"; then
            echo ${lib.escapeShellArg "Installing ${name} (${toString id})..."}
            # `install` covers apps already owned; `purchase` gets free ones.
            if ! mas_install install ${toString id} && ! mas_install purchase ${toString id}; then
              fail ${lib.escapeShellArg "could not install ${name} (${toString id}) from the App Store; are you signed in?"}
            fi
          fi
        '') cfg.masApps
      )}
      ${lib.optionalString cfg.onActivation.upgrade ''
        echo "Upgrading Mac App Store apps..."
        mas_install upgrade ${lib.escapeShellArgs (map toString (builtins.attrValues cfg.masApps))} || fail "mas upgrade failed"
      ''}
    ''}

    # 6. Uninstall formulae and casks that are not listed
    ${lib.optionalString (cfg.onActivation.cleanup == "uninstall") ''
      echo "Removing unlisted formulae and casks..."

      # Match by full name and by short name, so "user/tap/foo" matches an
      # installed "foo" and the other way round.
      declare -A WANT_BREW=() WANT_CASK=() REMOVE_FAILED=()
      for name in ${lib.escapeShellArgs brews}; do
        WANT_BREW["$name"]=1
        WANT_BREW["''${name##*/}"]=1
      done
      for name in ${lib.escapeShellArgs casks}; do
        WANT_CASK["$name"]=1
        WANT_CASK["''${name##*/}"]=1
      done

      # Removing a leaf can turn its dependencies into leaves, so repeat
      # until a pass removes nothing.
      PASS=0
      while [[ "$PASS" -lt 50 ]]; do
        PASS=$((PASS + 1))
        if ! LEAVES_JSON=$(nb leaves --json); then
          fail "nb leaves failed; skipping formula cleanup"
          break
        fi
        # A formula whose metadata could not be fetched hides its own
        # dependencies, which would then look like leaves. Removing nothing
        # is safer than removing a dependency.
        UNRESOLVED=$("$JQ" -r '(.unresolved // []) | join(", ")' <<<"$LEAVES_JSON")
        if [[ -n "$UNRESOLVED" ]]; then
          fail "skipping formula cleanup: could not fetch metadata for $UNRESOLVED"
          break
        fi
        LEAVES=$("$JQ" -r '.packages[].name' <<<"$LEAVES_JSON")
        REMOVED=0
        while IFS= read -r pkg; do
          [[ -n "$pkg" ]] || continue
          [[ -n "''${WANT_BREW[$pkg]:-}" || -n "''${WANT_BREW[''${pkg##*/}]:-}" ]] && continue
          [[ -n "''${REMOVE_FAILED[$pkg]:-}" ]] && continue
          echo "Removing unlisted formula: $pkg"
          if nb remove "$pkg"; then
            REMOVED=$((REMOVED + 1))
          else
            REMOVE_FAILED["$pkg"]=1
            fail "could not remove formula $pkg"
          fi
        done <<<"$LEAVES"
        [[ "$REMOVED" -gt 0 ]] || break
      done

      if CASKS=$(nb list --json | "$JQ" -r '.packages[] | select(.kind == "cask") | .name'); then
        while IFS= read -r cask; do
          [[ -n "$cask" ]] || continue
          [[ -n "''${WANT_CASK[$cask]:-}" || -n "''${WANT_CASK[''${cask##*/}]:-}" ]] && continue
          echo "Removing unlisted cask: $cask"
          nb remove --cask "$cask" || fail "could not remove cask $cask"
        done <<<"$CASKS"
      else
        fail "nb list failed; skipping cask cleanup"
      fi
    ''}

    # 7. Free the download cache
    ${lib.optionalString cfg.onActivation.cleanupCache ''
      echo "Cleaning up the nanobrew download cache..."
      nb cleanup || fail "nb cleanup failed"
    ''}

    if [[ ''${#FAILURES[@]} -gt 0 ]]; then
      >&2 echo "nix-nanobrew: finished with ''${#FAILURES[@]} problem(s):"
      for f in "''${FAILURES[@]}"; do
        >&2 echo "  - $f"
      done
      ${lib.optionalString cfg.onActivation.failOnError "exit 1"}
    fi
    echo "━━━ nanobrew: done ━━━"
  '';

  setupNanobrew = pkgs.writeShellScript "setup-nanobrew" setupNanobrewText;
in
{
  options.nix-nanobrew = {
    enable = lib.mkEnableOption "nanobrew, a fast Homebrew-compatible package manager";

    package = lib.mkOption {
      description = ''
        The nanobrew package to use. Defaults to the prebuilt release binary;
        set it to `nix-nanobrew.packages.''${system}.nanobrew-from-source` to
        build it locally instead.
      '';
      type = types.package;
    };

    masPackage = lib.mkPackageOption pkgs "mas" { };

    user = lib.mkOption {
      description = "The user who owns /opt/nanobrew and runs nanobrew.";
      type = types.nullOr types.str;
      default = config.system.primaryUser or null;
      defaultText = lib.literalExpression "config.system.primaryUser";
    };

    group = lib.mkOption {
      description = "The group that owns /opt/nanobrew.";
      type = types.str;
      default = "admin";
    };

    autoMigrate = lib.mkOption {
      description = ''
        Whether to move the listed `brews` and `casks` from Homebrew
        (`${homebrewPrefix}`) to nanobrew. Homebrew itself and anything not
        listed are left alone.

        - A listed cask that Homebrew installed is uninstalled with
          `brew uninstall --cask` (app data is kept) and installed with
          nanobrew, which will not overwrite another tool's app. If nanobrew
          cannot install it, Homebrew reinstalls it.
        - A listed formula is installed with nanobrew; Homebrew's copy is
          then uninstalled, followed by `brew autoremove`.

        Each package is checked on every activation, so this is safe to
        leave on; once everything has moved, it does nothing.
      '';
      type = types.bool;
      default = false;
    };

    brews = lib.mkOption {
      description = ''
        Formulae to install. Tap formulae are written as `user/tap/name`.
      '';
      type = types.listOf packageName;
      default = [ ];
      example = [
        "jq"
        "netbirdio/tap/netbird"
      ];
    };

    casks = lib.mkOption {
      description = ''
        Casks to install. Tap casks are written as `user/tap/name`.
      '';
      type = types.listOf packageName;
      default = [ ];
      example = [
        "iina"
        "mhaeuser/mhaeuser/battery-toolkit"
      ];
    };

    masApps = lib.mkOption {
      description = ''
        Mac App Store apps to install with `mas`, as `name = id`. The name is
        only used in messages. You must be signed in to the App Store, and
        apps that are not free must have been bought already.

        Apps removed from this set are not uninstalled.
      '';
      type = types.attrsOf types.ints.positive;
      default = { };
      example = {
        Xcode = 497799835;
        TestFlight = 899247664;
      };
    };

    telemetry = lib.mkOption {
      description = ''
        Whether nanobrew may send its anonymized download telemetry
        (see <https://github.com/justrach/nanobrew#download-telemetry>).
        When false, it is turned off with `nb telemetry off` on activation
        and `NANOBREW_NO_TELEMETRY` is set for every shell. When true, the
        setting is left as it is.
      '';
      type = types.bool;
      default = true;
    };

    extraEnv = lib.mkOption {
      description = "Extra environment variables for nanobrew and mas during activation.";
      type = types.attrsOf types.str;
      default = { };
    };

    onActivation = {
      autoUpdate = lib.mkOption {
        description = "Whether to refresh the nanobrew registry (`nb update-registry`) on activation.";
        type = types.bool;
        default = false;
      };
      upgrade = lib.mkOption {
        description = "Whether to upgrade all formulae and casks (`nb upgrade`) on activation.";
        type = types.bool;
        default = false;
      };
      cleanup = lib.mkOption {
        description = ''
          What to do with formulae and casks that are installed but not listed:

          - `"none"`: leave them alone.
          - `"uninstall"`: uninstall them, including formulae that were only
            needed by them. Dependencies of listed formulae are kept.
        '';
        type = types.enum [
          "none"
          "uninstall"
        ];
        default = "none";
      };
      cleanupCache = lib.mkOption {
        description = ''
          Whether to run `nb cleanup` at the end of activation. It deletes
          downloaded bottles and casks, cached API data and temporary files,
          and store entries no installed package uses. Installed packages are
          not touched; nanobrew downloads files again when it needs them.
        '';
        type = types.bool;
        default = false;
      };
      failOnError = lib.mkOption {
        description = ''
          Whether a failed install, upgrade or removal fails the activation.
          When false, problems are listed at the end of the activation output.
        '';
        type = types.bool;
        default = false;
      };
    };

    enableBashIntegration = lib.mkEnableOption "nanobrew bash integration" // {
      default = true;
    };
    enableFishIntegration = lib.mkEnableOption "nanobrew fish integration" // {
      default = true;
    };
    enableZshIntegration = lib.mkEnableOption "nanobrew zsh integration" // {
      default = true;
    };

    _activationScriptText = lib.mkOption {
      type = types.str;
      internal = true;
      readOnly = true;
      default = setupNanobrewText;
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isDarwin && pkgs.stdenv.hostPlatform.isAarch64;
        message = ''
          nix-nanobrew only supports nix-darwin on Apple Silicon (aarch64-darwin).
          nixpkgs and nix-darwin dropped Intel Macs after 26.05.
        '';
      }
      {
        assertion = cfg.masApps == { } || lib.versionAtLeast (cfg.masPackage.version or "0") "4.1";
        message = "nix-nanobrew.masApps needs mas 4.1 or newer (nix-nanobrew.masPackage).";
      }
      {
        # nix-darwin moved activation to root in
        # <https://github.com/nix-darwin/nix-darwin/pull/1341>.
        assertion = options.system ? primaryUser;
        message = "nix-nanobrew needs a nix-darwin version with system-wide activation.";
      }
      {
        assertion = cfg.user != null;
        message = "nix-nanobrew.user must be set (or set system.primaryUser).";
      }
      {
        assertion = lib.all (name: !lib.hasInfix ".." name) (cfg.brews ++ cfg.casks);
        message = "nix-nanobrew: package names must not contain \"..\".";
      }
    ];

    warnings = lib.optional ((config.homebrew.enable or false) && overlap != [ ]) ''
      nix-nanobrew: these packages are in both homebrew and nix-nanobrew:
      ${lib.concatStringsSep ", " overlap}. Install each with only one of them.
    '';

    programs.bash.interactiveShellInit = lib.mkIf cfg.enableBashIntegration (lib.mkAfter shellInit);
    programs.zsh.interactiveShellInit = lib.mkIf cfg.enableZshIntegration (lib.mkAfter zshShellInit);
    programs.fish.interactiveShellInit = lib.mkIf cfg.enableFishIntegration (
      lib.mkAfter ''
        fish_add_path --global --prepend --move ${nanobrewPrefix}/bin
        if test -d ${nanobrewPrefix}/share/fish/vendor_completions.d
          if not contains ${nanobrewPrefix}/share/fish/vendor_completions.d $fish_complete_path
            set --global --prepend fish_complete_path ${nanobrewPrefix}/share/fish/vendor_completions.d
          end
        end
      ''
    );

    environment.systemPath = [ "${nanobrewPrefix}/bin" ];
    environment.systemPackages = [ cfg.package ];
    environment.variables = {
      NANOBREW_PREFIX = nanobrewPrefix;
    }
    // lib.optionalAttrs (!cfg.telemetry) { NANOBREW_NO_TELEMETRY = "1"; };

    # Also applies to nb/brew during activation.
    nix-nanobrew.extraEnv = lib.mkMerge [
      (lib.mkIf (!cfg.telemetry) { NANOBREW_NO_TELEMETRY = "1"; })
      (lib.mkIf cfg.autoMigrate { HOMEBREW_NO_AUTO_UPDATE = lib.mkDefault "1"; })
    ];

    system.activationScripts.postActivation.text = lib.mkAfter ''
      ${setupNanobrew}
    '';

    # Skip nix-darwin's "is Homebrew installed?" check when its homebrew
    # module is also enabled. See https://github.com/LnL7/nix-darwin/pull/1178
    system.checks.text = lib.mkIf (config.homebrew.enable or false) (
      lib.mkBefore ''
        # shellcheck disable=SC2034
        INSTALLING_HOMEBREW=1
      ''
    );
  };
}
