# nanobrew, built from the release tag pinned in ./sources.json.
#
# `zig` must match the version upstream CI used for that tag
# (`sources.zig`); flake.nix passes the matching zig-overlay package.
{
  lib,
  stdenv,
  fetchFromGitHub,
  zig,
}:
let
  sources = lib.importJSON ./sources.json;

  # Like upstream's Linux release, build a static musl binary: Zig would
  # otherwise use the FHS dynamic loader path, which Nix does not have.
  zigTargetFlag = lib.optionalString stdenv.hostPlatform.isLinux "-Dtarget=${stdenv.hostPlatform.parsed.cpu.name}-linux-musl";
in
stdenv.mkDerivation {
  pname = "nanobrew";
  inherit (sources) version;

  src = fetchFromGitHub {
    inherit (sources.src)
      owner
      repo
      rev
      hash
      ;
  };

  nativeBuildInputs = [ zig ];

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
    zig build -Doptimize=ReleaseFast ${zigTargetFlag}
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 zig-out/bin/nb "$out/libexec/nanobrew/nb"
    install -Dm755 ${./nb-wrapper.sh} "$out/bin/nb"
    substituteInPlace "$out/bin/nb" \
      --subst-var out \
      --subst-var-by version "$version"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    "$out/libexec/nanobrew/nb" --version | grep -F "$version"
  '';

  passthru = { inherit sources; };

  meta = {
    description = "Fast Homebrew alternative written in Zig (built from source)";
    homepage = "https://github.com/justrach/nanobrew";
    changelog = "https://github.com/justrach/nanobrew/releases/tag/v${sources.version}";
    license = lib.licenses.asl20;
    mainProgram = "nb";
    platforms = [
      "aarch64-darwin"
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
