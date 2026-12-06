# nanobrew installation manager for nix-darwin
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
  shortName = name: lib.last (lib.splitString "/" name);
  dedupByShort =
    xs:
    (builtins.foldl'
      (
        a: x:
        let
          s = shortName x;
        in
        if a.seen ? ${s} then
          a
        else
          {
            seen = a.seen // {
              ${s} = true;
            };
            out = a.out ++ [ x ];
          }
      )
      {
        seen = { };
        out = [ ];
      }
      xs
    ).out;

  brews = dedupByShort cfg.brews;
  casks = dedupByShort cfg.casks;
  minMacosMajor = 14;
  nanobrewRoot = "/opt/nanobrew";
  nanobrewPrefix = "${nanobrewRoot}/prefix";
  nixMarker = "${nanobrewRoot}/.managed_by_nix_darwin";
  homebrewPrefix = "/opt/homebrew";
  keepInHomebrewFile = "${nanobrewRoot}/.nix-nanobrew-keep-in-homebrew";

  # Reject leading `.` or `-` (prevents `.`, `..`, and CLI flag injection).
  nameSeg = "[A-Za-z0-9@_+][A-Za-z0-9@._+-]*";
  packageName = types.strMatching "${nameSeg}(/${nameSeg}/${nameSeg})?";

  shellInit = ''
    _nb_bin=${nanobrewPrefix}/bin
    if [ -z "$PATH" ]; then
      export PATH="$_nb_bin"
    else
      PATH=":$PATH:"
      while [ "''${PATH#*:$_nb_bin:}" != "$PATH" ]; do PATH="''${PATH%%:$_nb_bin:*}:''${PATH#*:$_nb_bin:}"; done
      if [ "$PATH" = ":" ]; then export PATH="$_nb_bin"; else PATH="''${PATH#:}"; export PATH="$_nb_bin:''${PATH%:}"; fi
    fi
    unset _nb_bin
    [ -d "${nanobrewPrefix}/share/man" ] && export MANPATH="${nanobrewPrefix}/share/man:''${MANPATH:-}"
  '';
  zshShellInit = shellInit + ''
    [ -d "${nanobrewPrefix}/share/zsh/site-functions" ] && fpath=("${nanobrewPrefix}/share/zsh/site-functions" $fpath)
  '';

  hbNames =
    k: map (p: shortName (if builtins.isAttrs p then p.name else p)) (config.homebrew.${k} or [ ]);
  overlap = lib.concatMap (k: lib.intersectLists (hbNames k) (map shortName cfg.${k})) [
    "brews"
    "casks"
  ];
  extraEnvArgs = lib.escapeShellArgs (lib.mapAttrsToList (k: v: "${k}=${v}") cfg.extraEnv);

  setupNanobrewText = ''
    # shellcheck disable=SC2016,SC2034,SC2043,SC2209
    set -uo pipefail
    export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/run/current-system/sw/bin"

    NB=${lib.escapeShellArg "${cfg.package}/bin/nb"}
    JQ=${lib.escapeShellArg (lib.getExe pkgs.jq)}
    ${lib.optionalString (cfg.masApps != { }) "MAS=${lib.escapeShellArg "${cfg.masPackage}/bin/mas"}"}
    BREW=${lib.escapeShellArg "${homebrewPrefix}/bin/brew"}
    NB_USER=${lib.escapeShellArg cfg.user}
    NB_GROUP=${lib.escapeShellArg cfg.group}
    NB_VERSION=${lib.escapeShellArg (cfg.package.version or "unknown")}

    BUNDLE_FILE=""
    trap 'rm -f "''${BUNDLE_FILE:-}"' EXIT
    FAILURES=()
    fail() { FAILURES+=("$1"); >&2 echo "nix-nanobrew: warning: $1"; }
    has() { [[ "$1" == *$'\n'"$2"$'\n'* ]]; }

    NB_UID=$(id -u "$NB_USER" 2>/dev/null) || { >&2 echo "nix-nanobrew: error: user $NB_USER does not exist"; exit 1; }
    NB_GID=""
    if [[ -r /etc/group ]]; then
      while IFS=: read -r _g _ _id _; do [[ "$_g" == "$NB_GROUP" ]] && { NB_GID="$_id"; break; }; done < /etc/group
    fi
    [[ -n "$NB_GID" ]] || NB_GID=$(dscl . -read "/Groups/$NB_GROUP" PrimaryGroupID 2>/dev/null | awk '{ print $2 }') || true
    [[ -n "$NB_GID" ]] || { >&2 echo "nix-nanobrew: error: group $NB_GROUP does not exist"; exit 1; }

    as_user() { /usr/bin/sudo -H -u "$NB_USER" -- /usr/bin/env PATH="$PATH" ${extraEnvArgs} "$@"; }
    nb() { as_user "$NB" "$@"; }
    ${lib.optionalString (cfg.masApps != { }) ''
      mas_install() { /usr/bin/env SUDO_USER="$NB_USER" SUDO_UID="$NB_UID" SUDO_GID="$NB_GID" ${extraEnvArgs} "$MAS" "$@"; }
    ''}

    MACOS_VER=""
    if [[ -r /System/Library/CoreServices/SystemVersion.plist ]]; then
      _n=0
      while IFS= read -r _l; do
        if [[ "$_n" -eq 1 ]]; then _l="''${_l#*<string>}"; MACOS_VER="''${_l%%</string>*}"; break; fi
        [[ "$_l" == *"<key>ProductVersion</key>"* ]] && _n=1
      done < /System/Library/CoreServices/SystemVersion.plist
    fi
    [[ -n "$MACOS_VER" ]] || MACOS_VER=$(sw_vers -productVersion)
    if [[ "''${MACOS_VER%%.*}" -lt ${toString minMacosMajor} ]]; then
      >&2 echo "nix-nanobrew: error: macOS ${toString minMacosMajor} or newer is required (this is $MACOS_VER)"; exit 1
    fi

    echo "━━━ nanobrew $NB_VERSION ━━━"

    # 1. Initialize /opt/nanobrew (only on first run or version/owner/telemetry change)
    MARKER_VALUE="$NB_VERSION:$NB_UID:$NB_GID:${if cfg.telemetry then "1" else "0"}"
    CUR_MARKER=""
    [[ -r "${nixMarker}" ]] && IFS= read -r CUR_MARKER < "${nixMarker}"
    if [[ ! -d "${nanobrewPrefix}/Cellar" || "$CUR_MARKER" != "$MARKER_VALUE" ]]; then
      echo "Initializing ${nanobrewRoot}..."
      env -u SUDO_USER "$NB" init || { >&2 echo "nix-nanobrew: error: nb init failed"; exit 1; }
      chown -R "$NB_UID:$NB_GID" "${nanobrewRoot}" || { >&2 echo "nix-nanobrew: error: chown failed"; exit 1; }
      [[ "''${CUR_MARKER%%:*}" != "$NB_VERSION" ]] && rm -f "${keepInHomebrewFile}"
      ${lib.optionalString (
        !cfg.telemetry
      ) ''nb telemetry off >/dev/null || fail "could not turn off nanobrew telemetry"''}
      printf '%s\n' "$MARKER_VALUE" > "${nixMarker}"
    fi

    LUC=""
    [[ -r "${nanobrewRoot}/cache/last_update_check" ]] && IFS= read -r LUC < "${nanobrewRoot}/cache/last_update_check"
    if [[ "$LUC" != "9999999999" ]]; then
      as_user /bin/sh -c 'printf 9999999999 > "$1"' sh "${nanobrewRoot}/cache/last_update_check" \
        || fail "could not disable the nanobrew update check"
    fi

    NB_CASKS=$'\n' NB_CASKS_LOADED=0 KEEP_HB=$'\n'
    load_nb_casks() {
      [[ "$NB_CASKS_LOADED" -eq 1 ]] && return 0
      local _o
      if _o=$(nb list --json 2>/dev/null | "$JQ" -r '.packages[] | select(.kind == "cask") | .name | split("/") | last'); then
        NB_CASKS=$'\n'"$_o"$'\n'; NB_CASKS_LOADED=1; return 0
      fi
      NB_CASKS=$'\n'; return 1
    }
    if [[ -r "${keepInHomebrewFile}" ]]; then
      while IFS= read -r _k; do [[ -n "$_k" ]] && KEEP_HB+="$_k"$'\n'; done < "${keepInHomebrewFile}"
    fi

    # 2. Move listed casks from Homebrew to nanobrew
    ${lib.optionalString (cfg.autoMigrate && casks != [ ]) ''
      if [[ -x "$BREW" ]]; then
        for cask in ${lib.escapeShellArgs casks}; do
          short="''${cask##*/}"
          [[ -d "${homebrewPrefix}/Caskroom/$short" ]] || continue
          load_nb_casks || true
          has "$NB_CASKS" "$short" && continue
          if has "$KEEP_HB" "$short"; then
            echo "Keeping $cask with Homebrew (listed in ${keepInHomebrewFile})."; continue
          fi
          if ! INSTALLABLE=$(nb info --cask --json "$cask" 2>/dev/null \
            | "$JQ" -r '[.packages[0].artifacts[]?.type | select(. != "uninstall")] | length'); then
            fail "not moving $cask from Homebrew: nanobrew does not know this cask"; continue
          fi
          if [[ "$INSTALLABLE" == "0" ]]; then
            fail "not moving $cask from Homebrew: nanobrew cannot install any of its artifacts"; continue
          fi
          echo "Moving cask $cask from Homebrew to nanobrew..."
          if ! as_user "$BREW" uninstall --cask "$short"; then
            fail "could not uninstall $cask with Homebrew; it stays with Homebrew"; continue
          fi
          if nb install --cask "$cask"; then
            NB_CASKS+="$short"$'\n'
          else
            fail "nanobrew could not install $cask; reinstalling it with Homebrew and keeping it there"
            printf '%s\n' "$short" >> "${keepInHomebrewFile}"
            KEEP_HB+="$short"$'\n'
            as_user "$BREW" install --cask "$cask" || fail "could not reinstall $cask with Homebrew"
          fi
        done
      fi
    ''}

    # 3. Refresh registry and upgrade
    ${lib.optionalString cfg.onActivation.autoUpdate ''nb update-registry || fail "nb update-registry failed"''}
    ${lib.optionalString cfg.onActivation.upgrade ''nb upgrade || fail "nb upgrade failed for some packages"''}

    # 4. Install missing brews and casks
    ${lib.optionalString (brews != [ ] || casks != [ ]) ''
      BUNDLE=""
      for brew in ${lib.escapeShellArgs brews}; do
        [[ -d "${nanobrewPrefix}/Cellar/''${brew##*/}" ]] || BUNDLE+="brew \"$brew\""$'\n'
      done
      ${lib.optionalString (casks != [ ]) ''
        load_nb_casks || fail "nb list failed; attempting cask installs"
        for cask in ${lib.escapeShellArgs casks}; do
          short="''${cask##*/}"
          has "$NB_CASKS" "$short" && continue
          ${lib.optionalString cfg.autoMigrate ''if has "$KEEP_HB" "$short" || [[ -d "${homebrewPrefix}/Caskroom/$short" ]]; then continue; fi''}
          BUNDLE+="cask \"$cask\""$'\n'
        done
      ''}
      if [[ -n "$BUNDLE" ]]; then
        echo "Installing:"; printf '%s' "$BUNDLE" | sed 's/^/  /'
        BUNDLE_FILE=$(mktemp "${nanobrewRoot}/cache/nix-nanobrew-bundle.XXXXXX")
        printf '%s' "$BUNDLE" > "$BUNDLE_FILE"
        chown "$NB_UID:$NB_GID" "$BUNDLE_FILE"; chmod 644 "$BUNDLE_FILE"
        nb bundle install "$BUNDLE_FILE" || fail "some brews or casks failed to install"
        rm -f "$BUNDLE_FILE"; BUNDLE_FILE=""
      else
        echo "All brews and casks are installed."
      fi
    ''}

    ${lib.optionalString (cfg.autoMigrate && brews != [ ]) ''
      if [[ -x "$BREW" ]]; then
        MOVED=0
        for brew in ${lib.escapeShellArgs brews}; do
          short="''${brew##*/}"
          [[ -d "${homebrewPrefix}/Cellar/$short" && -d "${nanobrewPrefix}/Cellar/$short" ]] || continue
          echo "Removing Homebrew's copy of $brew (now installed by nanobrew)..."
          if as_user "$BREW" uninstall --formula "$short"; then MOVED=$((MOVED + 1)); else fail "could not remove Homebrew's copy of $brew"; fi
        done
        [[ "$MOVED" -gt 0 ]] && { as_user "$BREW" autoremove || fail "brew autoremove failed"; }
      fi
    ''}

    # 5. Install Mac App Store apps
    ${lib.optionalString (cfg.masApps != { }) ''
      echo "Installing Mac App Store apps..."
      INSTALLED_MAS=$'\n'$(as_user "$MAS" list 2>/dev/null | awk '{ print $1 }')$'\n' || INSTALLED_MAS=$'\n'
      ${lib.concatStrings (
        lib.mapAttrsToList (name: id: ''
          if ! has "$INSTALLED_MAS" ${toString id}; then
            echo ${lib.escapeShellArg "Installing ${name} (${toString id})..."}
            if mas_install install ${toString id} || mas_install purchase ${toString id}; then
              INSTALLED_MAS+=${toString id}$'\n'
            else
              fail ${lib.escapeShellArg "could not install ${name} (${toString id}) from the App Store; are you signed in?"}
            fi
          fi
        '') cfg.masApps
      )}
      ${lib.optionalString cfg.onActivation.upgrade ''
        mas_install upgrade ${lib.escapeShellArgs (map toString (lib.unique (builtins.attrValues cfg.masApps)))} || fail "mas upgrade failed"
      ''}
    ''}

    # 6. Uninstall unlisted formulae and casks
    ${lib.optionalString (cfg.onActivation.cleanup == "uninstall") ''
      echo "Removing unlisted formulae and casks..."
      WANT_BREW=$'\n' WANT_CASK=$'\n' REMOVE_FAILED=$'\n'
      for name in ${lib.escapeShellArgs brews}; do WANT_BREW+="$name"$'\n'"''${name##*/}"$'\n'; done
      for name in ${lib.escapeShellArgs casks}; do WANT_CASK+="$name"$'\n'"''${name##*/}"$'\n'; done

      PASS=0
      while [[ "$PASS" -lt 50 ]]; do
        PASS=$((PASS + 1))
        if ! LEAVES_OUT=$(nb leaves --json | "$JQ" -r 'if ((.unresolved // []) | length) > 0 then "UNRESOLVED:" + ((.unresolved // []) | join(", ")) else .packages[].name end'); then
          fail "nb leaves failed; skipping formula cleanup"; break
        fi
        if [[ "$LEAVES_OUT" == UNRESOLVED:* ]]; then
          fail "skipping formula cleanup: could not fetch metadata for ''${LEAVES_OUT#UNRESOLVED:}"; break
        fi
        REMOVED=0
        while IFS= read -r pkg; do
          [[ -n "$pkg" ]] || continue
          if has "$WANT_BREW" "$pkg" || has "$WANT_BREW" "''${pkg##*/}" || has "$REMOVE_FAILED" "$pkg"; then continue; fi
          echo "Removing unlisted formula: $pkg"
          if nb remove "$pkg"; then REMOVED=$((REMOVED + 1)); else REMOVE_FAILED+="$pkg"$'\n'; fail "could not remove formula $pkg"; fi
        done <<<"$LEAVES_OUT"
        [[ "$REMOVED" -gt 0 ]] || break
        [[ "$PASS" -eq 50 ]] && fail "formula cleanup hit pass limit (50)"
      done

      if CASKS=$(nb list --json | "$JQ" -r '.packages[] | select(.kind == "cask") | .name'); then
        while IFS= read -r cask; do
          [[ -n "$cask" ]] || continue
          if has "$WANT_CASK" "$cask" || has "$WANT_CASK" "''${cask##*/}"; then continue; fi
          echo "Removing unlisted cask: $cask"
          nb remove --cask "$cask" || fail "could not remove cask $cask"
        done <<<"$CASKS"
      else
        fail "nb list failed; skipping cask cleanup"
      fi
    ''}

    # 7. Free download cache
    ${lib.optionalString cfg.onActivation.cleanupCache ''nb cleanup || fail "nb cleanup failed"''}

    if [[ ''${#FAILURES[@]} -gt 0 ]]; then
      >&2 echo "nix-nanobrew: finished with ''${#FAILURES[@]} problem(s):"
      for f in "''${FAILURES[@]}"; do >&2 echo "  - $f"; done
      ${lib.optionalString cfg.onActivation.failOnError "exit 1"}
    fi
    echo "━━━ nanobrew: done ━━━"
  '';

  setupNanobrew = pkgs.writeShellScript "setup-nanobrew" setupNanobrewText;
  mkOpt =
    type: default: description:
    lib.mkOption { inherit type default description; };
  mkShellOpt = d: lib.mkEnableOption d // { default = true; };
in
{
  options.nix-nanobrew = {
    enable = lib.mkEnableOption "nanobrew, a fast Homebrew-compatible package manager";
    package = lib.mkOption {
      type = types.package;
      description = "The nanobrew package (defaults to prebuilt; use `nanobrew-from-source` to build locally).";
    };
    masPackage = lib.mkPackageOption pkgs "mas" { };
    user = lib.mkOption {
      type = types.nullOr types.str;
      default = config.system.primaryUser or null;
      defaultText = lib.literalExpression "config.system.primaryUser";
      description = "The user who owns /opt/nanobrew and runs nanobrew.";
    };
    group = mkOpt types.str "admin" "The group that owns /opt/nanobrew.";
    autoMigrate =
      mkOpt types.bool false
        "Move listed `brews` and `casks` from Homebrew (`${homebrewPrefix}`) to nanobrew.";
    brews = mkOpt (types.listOf packageName) [ ] "Formulae to install (`name` or `user/tap/name`).";
    casks = mkOpt (types.listOf packageName) [ ] "Casks to install (`name` or `user/tap/name`).";
    masApps =
      mkOpt (types.attrsOf types.ints.positive) { }
        "Mac App Store apps as `name = id` (never uninstalled).";
    telemetry =
      mkOpt types.bool true
        "Allow nanobrew download telemetry; when false, turns it off and sets `NANOBREW_NO_TELEMETRY=1`.";
    extraEnv =
      mkOpt (types.attrsOf types.str) { }
        "Extra environment variables for nanobrew and mas during activation.";
    onActivation = {
      autoUpdate =
        mkOpt types.bool false
          "Refresh the nanobrew registry (`nb update-registry`) on activation.";
      upgrade = mkOpt types.bool false "Upgrade all formulae, casks, and `masApps` on activation.";
      cleanup = mkOpt (types.enum [
        "none"
        "uninstall"
      ]) "none" "Set to `\"uninstall\"` to remove unlisted formulae and casks.";
      cleanupCache =
        mkOpt types.bool false
          "Run `nb cleanup` at the end of activation to free cached downloads.";
      failOnError = mkOpt types.bool false "Fail activation if any install, upgrade, or removal fails.";
    };
    enableBashIntegration = mkShellOpt "nanobrew bash integration";
    enableFishIntegration = mkShellOpt "nanobrew fish integration";
    enableZshIntegration = mkShellOpt "nanobrew zsh integration";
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
        message = "nix-nanobrew only supports nix-darwin on Apple Silicon (aarch64-darwin).";
      }
      {
        assertion = cfg.masApps == { } || lib.versionAtLeast (cfg.masPackage.version or "0") "4.1";
        message = "nix-nanobrew.masApps needs mas 4.1 or newer (nix-nanobrew.masPackage).";
      }
      {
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
      {
        assertion = lib.all (k: k != "" && !lib.hasInfix "=" k) (builtins.attrNames cfg.extraEnv);
        message = "nix-nanobrew.extraEnv keys must be non-empty and must not contain \"=\".";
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
          contains ${nanobrewPrefix}/share/fish/vendor_completions.d $fish_complete_path
            or set --global --prepend fish_complete_path ${nanobrewPrefix}/share/fish/vendor_completions.d
        end
      ''
    );

    environment.systemPath = [ "${nanobrewPrefix}/bin" ];
    environment.systemPackages = [ cfg.package ];
    environment.variables = {
      NANOBREW_PREFIX = nanobrewPrefix;
    }
    // lib.optionalAttrs (!cfg.telemetry) { NANOBREW_NO_TELEMETRY = "1"; };

    nix-nanobrew.extraEnv = lib.mkMerge [
      (lib.mkIf (!cfg.telemetry) { NANOBREW_NO_TELEMETRY = "1"; })
      (lib.mkIf cfg.autoMigrate { HOMEBREW_NO_AUTO_UPDATE = lib.mkDefault "1"; })
    ];

    system.activationScripts.postActivation.text = lib.mkAfter ''
      ${setupNanobrew}
    '';
    system.checks.text = lib.mkIf (config.homebrew.enable or false) (
      lib.mkBefore ''
        # shellcheck disable=SC2034
        INSTALLING_HOMEBREW=1
      ''
    );
  };
}
