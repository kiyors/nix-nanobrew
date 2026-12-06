# Move packages from an existing Homebrew installation to nanobrew.
#
# Listed packages that Homebrew installed are reinstalled with nanobrew and
# removed from Homebrew. Homebrew itself and unlisted packages stay.
{ ... }:
{
  nix-nanobrew = {
    enable = true;
    autoMigrate = true;
    brews = [ "tree" ];
    casks = [ "hiddenbar" ];
  };
}
