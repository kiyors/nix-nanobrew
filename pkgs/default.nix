{
  callPackage,
  zig,
}:
{
  nanobrew = callPackage ./nanobrew { };
  nanobrew-from-source = callPackage ./nanobrew {
    fromSource = true;
    inherit zig;
  };
}
