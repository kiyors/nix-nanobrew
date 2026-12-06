# A typical nix-nanobrew configuration.
{ ... }:
{
  nix-nanobrew = {
    enable = true;
    # user defaults to system.primaryUser
    telemetry = false; # opt out of nanobrew's download telemetry

    onActivation = {
      cleanup = "uninstall"; # remove formulae and casks that are not listed
      upgrade = true;
    };

    brews = [
      "jq"
      "wget"
      "ripgrep"
      "netbirdio/tap/netbird" # tap formulae: user/tap/name
    ];

    casks = [
      "iina"
      "raycast"
      "mhaeuser/mhaeuser/battery-toolkit"
    ];

    # Needs an App Store sign-in. Removing an entry does not uninstall the app.
    masApps = {
      Xcode = 497799835;
      TestFlight = 899247664;
    };
  };
}
