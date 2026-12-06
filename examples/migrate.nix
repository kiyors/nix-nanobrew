# Migrate packages from an existing Homebrew installation (runs once).
{ ... }:
{
  nix-nanobrew = {
    enable = true;
    autoMigrate = true;
    user = "yourname";
  };
}
