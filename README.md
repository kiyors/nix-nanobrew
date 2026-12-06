# nix-nanobrew

`nix-nanobrew` manages [nanobrew](https://github.com/justrach/nanobrew) (`nb`), a fast Homebrew-compatible package manager written in Zig, from nix-darwin.

It does the job of [nix-homebrew](https://github.com/zhaofengli/nix-homebrew) and nix-darwin's `homebrew` module together: it installs a pinned `nb`, sets up `/opt/nanobrew`, and installs your formulae, casks and Mac App Store apps on every `darwin-rebuild switch`.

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

1. `nb init` sets up `/opt/nanobrew` and gives it to `user`/`group`. This only runs on the first activation and when the nanobrew version changes.
2. With `autoMigrate`, packages from an existing Homebrew installation are copied over once.
3. With `onActivation.autoUpdate`, the registry is refreshed (`nb update-registry`). With `onActivation.upgrade`, all formulae and casks are upgraded (`nb upgrade`).
4. `brews` and `casks` are installed with `nb bundle install`.
5. `masApps` that are not installed yet are installed with [`mas`](https://github.com/mas-cli/mas).
6. With `onActivation.cleanup = "uninstall"`, formulae and casks that are not listed are uninstalled, along with formulae that only they needed.

A failure in steps 2–6 is listed at the end of the output but does not stop the activation, unless `onActivation.failOnError = true`.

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
| `masPackage` | `pkgs.mas` | The `mas` package. mas 4.1 and newer install as root, older versions as `user`. |
| `autoMigrate` | `false` | Copy packages from an existing Homebrew installation, once. |
| `extraEnv` | `{ }` | Extra environment variables for `nb` and `mas` during activation. |
| `onActivation.autoUpdate` | `false` | Run `nb update-registry`. |
| `onActivation.upgrade` | `false` | Run `nb upgrade` (formulae and casks) and `mas upgrade` for `masApps`. |
| `onActivation.cleanup` | `"none"` | `"uninstall"` removes formulae and casks that are not listed. |
| `onActivation.failOnError` | `false` | Fail the activation when an install, upgrade or removal fails. |
| `enable{Bash,Zsh,Fish}Integration` | `true` | Put `/opt/nanobrew/prefix/bin` first on `PATH` in interactive shells. |

> [!WARNING]
> `autoMigrate` together with `cleanup = "uninstall"` uninstalls every migrated package that is not in `brews` or `casks`. List what you want to keep first.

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

In this repository, [`scripts/update-nanobrew.sh`](scripts/update-nanobrew.sh) pins the latest release (binaries, source and Zig version), and the [update workflow](.github/workflows/update.yaml) runs it every Monday and opens a pull request. The same workflow also opens a pull request that updates both lock files.

## Using it next to nix-homebrew

Both can be enabled at once: nix-nanobrew skips nix-darwin's Homebrew check. nanobrew normally links `/opt/homebrew` to its own prefix, because some bottles have that path built in. When Homebrew owns `/opt/homebrew`, those bottles see Homebrew's files instead, and nix-nanobrew prints a warning.

## Development

```sh
nix develop          # nixfmt-tree, shellcheck, actionlint, jq
nix fmt              # format all Nix files
nix flake check      # formatting, shellcheck, actionlint and the package build
```

CI runs those checks, evaluates every system, builds both packages natively on macOS (Apple Silicon and Intel) and Linux (x86_64 and ARM), and activates real nix-darwin systems with nix-nanobrew against nixpkgs unstable and 25.11.

Pull requests opened by the update workflow with the default `GITHUB_TOKEN` do not start CI. Add a fine-grained token with contents and pull-requests write access as the `UPDATE_TOKEN` repository secret to fix that.

## License

MIT
