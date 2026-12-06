{
  callPackage,
  zig,
}:
{
  nanobrew = callPackage ./nanobrew { };
  nanobrew-from-source = callPackage ./nanobrew/from-source.nix { inherit zig; };
}
