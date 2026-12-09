# nix-nanobrew

`nix-nanobrew` manages [nanobrew](https://github.com/justrach/nanobrew) (`nb`), a fast Homebrew-compatible package manager written in Zig, from nix-darwin.

It does the job of [nix-homebrew](https://github.com/zhaofengli/nix-homebrew) and nix-darwin's `homebrew` module together: it installs a pinned `nb`, sets up `/opt/nanobrew`, and installs your formulae, casks and Mac App Store apps on every `darwin-rebuild switch`.

## Requirements

| | Supported |
|---|---|
| Mac | Apple Silicon (`aarch64-darwin`) |
| macOS | 14 Sonoma or newer |
| nixpkgs / nix-darwin | 26.11 and unstable (tested in CI); 26.05 until it goes out of support |

Intel Macs (`x86_64-darwin`) are not supported. nixpkgs 26.05 was the last release to support them, and nix-darwin dropped them at the same time. macOS 14 is the oldest version nixpkgs itself supports. The activation stops with an error on anything older.

The `nanobrew` package also builds for `x86_64-linux` and `aarch64-linux`, but the module is nix-darwin only.

## Quick start

```nix
{
  inputs = {
    nix-nanobrew.url = "github:kiyors/nix-nanobrew";
  };

  outputs = { nix-darwin, nix-nanobrew, ... }: {
    darwinConfigurations.macbook = nix-darwin.lib.darwinSystem {
      modules = [
        nix-nanobrew.darwinModules.nix-nanobrew
        {
          nix-nanobrew = {
            enable = true;
            # user defaults to system.primaryUser

            onActivation = {
              cleanup = "uninstall"; # remove unlisted formulae and casks
              upgrade = true;
            };

            brews = [ "jq" "netbirdio/tap/netbird" ];
            casks = [ "iina" "raycast" ];
            masApps = {
              Xcode = 497799835;
              TestFlight = 899247664;
            };
          };
        }
      ];
    };
  };
}
```

## What happens on activation

After the rest of the system is activated, as root:

1. `nb init` sets up `/opt/nanobrew` and gives it to `user`/`group`. This only runs on the first activation and when the nanobrew version changes. nanobrew's daily "run `nb update`" check is turned off, since the binary is updated through the flake, and with `telemetry = false` so is its telemetry.
2. With `autoMigrate`, listed casks that Homebrew installed are moved to nanobrew.
3. With `onActivation.autoUpdate`, the registry is refreshed (`nb update-registry`). With `onActivation.upgrade`, all formulae and casks are upgraded (`nb upgrade`).
4. `brews` and `casks` that are not installed yet are installed with `nb bundle install`. When everything is installed, nothing is fetched from the network. With `autoMigrate`, Homebrew's copies of the listed formulae are then removed.
5. `masApps` that are not installed yet are installed with [`mas`](https://github.com/mas-cli/mas).
6. With `onActivation.cleanup = "uninstall"`, formulae and casks that are not listed are uninstalled, along with formulae that only they needed.
7. With `onActivation.cleanupCache`, `nb cleanup` frees nanobrew's download cache.

A failure in steps 2–7 is listed at the end of the output but does not stop the activation, unless `onActivation.failOnError = true`.

## Options

| Option | Default | Description |
|--------|---------|-------------|
| `enable` | `false` | Install and manage nanobrew. |
| `package` | prebuilt binary | The `nb` package. See [Prebuilt or from source](#prebuilt-or-from-source). |
| `user` | `system.primaryUser` | Owner of `/opt/nanobrew`; nanobrew runs as this user. |
| `group` | `"admin"` | Group of `/opt/nanobrew`. |
| `brews` | `[ ]` | Formulae. Tap formulae are written `user/tap/name`. |
| `casks` | `[ ]` | Casks. Tap casks are written `user/tap/name`. |
| `masApps` | `{ }` | Mac App Store apps as `name = id`. Needs an App Store sign-in. Removed entries are not uninstalled. |
| `masPackage` | `pkgs.mas` | The `mas` package (4.1 or newer). |
| `autoMigrate` | `false` | Move the listed packages from Homebrew to nanobrew. See [Moving from Homebrew](#moving-from-homebrew). |
| `telemetry` | `true` | Set to `false` to turn off nanobrew's [download telemetry](https://github.com/justrach/nanobrew#download-telemetry) (`nb telemetry off` and `NANOBREW_NO_TELEMETRY=1`). `true` leaves nanobrew's own setting alone. |
| `extraEnv` | `{ }` | Extra environment variables for `nb` and `mas` during activation. |
| `onActivation.autoUpdate` | `false` | Run `nb update-registry`. |
| `onActivation.upgrade` | `false` | Run `nb upgrade` (formulae and casks) and `mas upgrade` for `masApps`. |
| `onActivation.cleanup` | `"none"` | `"uninstall"` removes formulae and casks that are not listed. |
| `onActivation.cleanupCache` | `false` | Run `nb cleanup` at the end: deletes downloaded bottles and casks, cached API data and unused store entries. Installed packages are not touched. |
| `onActivation.failOnError` | `false` | Fail the activation when an install, upgrade or removal fails. |
| `enable{Bash,Zsh,Fish}Integration` | `true` | Put `/opt/nanobrew/prefix/bin` first on `PATH` (plus manpages and zsh/fish completions) in interactive shells, after other shell setup, so it also comes before Homebrew's `brew shellenv`. `/opt/nanobrew/prefix/bin` is also added to `environment.systemPath`. |

## Moving from Homebrew

With `autoMigrate = true`, the packages in `brews` and `casks` move from Homebrew to nanobrew on the next activation, and Homebrew itself stays installed:

- A listed cask that Homebrew installed, and that nanobrew can install something from, is uninstalled with `brew uninstall --cask` and installed with nanobrew. nanobrew will not overwrite an app another tool installed, so Homebrew's copy has to go first. App data and settings are kept (no `--zap`). If nanobrew cannot install the cask, Homebrew reinstalls it, so the app is never lost, and the cask is listed in `/opt/nanobrew/.nix-nanobrew-keep-in-homebrew` so it is not tried again until the nanobrew version changes (or you delete that file).
- A listed formula is installed with nanobrew, then Homebrew's copy is uninstalled and `brew autoremove` drops its unused dependencies. Homebrew refuses to uninstall a formula other Homebrew formulae still need; those are reported and kept.
- A cask nanobrew does not know, or none of whose artifacts it supports (for example a `command_wrapper` CLI before nanobrew 0.1.217), stays with Homebrew and is reported.
- Packages you did not list stay with Homebrew.

Each package is checked on every activation, so it is fine to leave `autoMigrate` on. Turn off nix-darwin's `homebrew` module (or remove the moved packages from it) first, or it reinstalls them with Homebrew.

`nb migrate` is not used: it only records Homebrew's packages in nanobrew's database, while the files stay in Homebrew.

## Prebuilt or from source

`packages.<system>.nanobrew` (the default) is the official release binary from GitHub, pinned by version and hash in [`pkgs/nanobrew/sources.json`](pkgs/nanobrew/sources.json). It links only against `libSystem` on macOS and is static on Linux, so nothing has to be compiled.

`packages.<system>.nanobrew-from-source` builds the same release tag with the Zig version that upstream used for it:

```nix
nix-nanobrew.package = inputs.nix-nanobrew.packages.${pkgs.stdenv.hostPlatform.system}.nanobrew-from-source;
```

Both follow tagged releases, not upstream's `main` branch.

## Updating nanobrew

`nb` lives in the read-only Nix store, so `nb update`, `nb self-update` and `nb autoupdate` are blocked and print a hint. Update the flake input instead:

```sh
nix flake update nix-nanobrew
darwin-rebuild switch --flake .
```

In this repository, [`scripts/update-nanobrew.sh`](scripts/update-nanobrew.sh) pins the latest release (binaries, source and Zig version), and the [update workflow](.github/workflows/update.yaml) runs it every Monday, opens a pull request, and auto-merges it. The same workflow also opens and auto-merges a pull request that updates both lock files.

## Using it next to nix-homebrew

Both can be enabled at once: nix-nanobrew skips nix-darwin's Homebrew check. nanobrew normally links `/opt/homebrew` to its own prefix, because some bottles have that path built in. When Homebrew owns `/opt/homebrew`, those bottles see Homebrew's files instead (`nb init` notes this when it runs).

## Uninstalling

Set `nix-nanobrew.enable = false` and switch. That removes `nb` and the shell integration, but leaves `/opt/nanobrew` and the apps it installed. To remove those too, uninstall the casks first (`nb remove --cask <name>`, or switch once with `brews = [ ]`, `casks = [ ]` and `cleanup = "uninstall"`), then:

```sh
sudo rm -rf /opt/nanobrew
# Only if they point into /opt/nanobrew:
sudo rm /opt/nb /opt/homebrew
```

## Development

```sh
nix develop          # nixfmt-tree, shellcheck, actionlint, jq
nix fmt              # format all Nix files
nix flake check      # formatting, shellcheck, actionlint and the package build
```

CI runs those checks, evaluates every system and test, builds both packages natively on Apple Silicon macOS and on Linux (x86_64 and ARM), and activates real nix-darwin systems with nix-nanobrew against nixpkgs and nix-darwin unstable and 26.11, on macOS 15 and macOS 26 runners. Supported releases are listed in [`ci/flake.nix`](ci/flake.nix).

Pull requests opened by the update workflow with the default `GITHUB_TOKEN` do not start CI. Add a fine-grained token with contents and pull-requests write access as the `UPDATE_TOKEN` repository secret to fix that.

## License

MIT
