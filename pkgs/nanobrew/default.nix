{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  fetchFromGitHub,
  zig ? null,
  fromSource ? false,
}:
let
  sources = lib.importJSON ./sources.json;
  drvStdenv = if fromSource then stdenv else stdenvNoCC;
  inherit (drvStdenv.hostPlatform) system isLinux parsed;
  binary =
    sources.binaries.${system}
      or (throw "nanobrew: no prebuilt binary for ${system}; use nanobrew-from-source instead");
  zigTarget = lib.optionalString isLinux "-Dtarget=${parsed.cpu.name}-linux-musl";
in
drvStdenv.mkDerivation (
  {
    pname = "nanobrew";
    inherit (sources) version;
    dontConfigure = true;
    installPhase = ''
      runHook preInstall
      install -Dm755 ${if fromSource then "zig-out/bin/nb" else "nb"} "$out/libexec/nanobrew/nb"
      install -Dm755 ${./nb-wrapper.sh} "$out/bin/nb"
      substituteInPlace "$out/bin/nb" --subst-var out --subst-var-by version "$version"
      runHook postInstall
    '';
    doInstallCheck = true;
    installCheckPhase = ''"$out/libexec/nanobrew/nb" --version | grep -F "$version"'';
    passthru = { inherit sources; };
    meta = {
      description = "Fast Homebrew alternative written in Zig (${
        if fromSource then "built from source" else "prebuilt binary"
      })";
      homepage = "https://github.com/justrach/nanobrew";
      changelog = "https://github.com/justrach/nanobrew/releases/tag/v${sources.version}";
      license = lib.licenses.asl20;
      mainProgram = "nb";
      platforms = builtins.attrNames sources.binaries;
    }
    // lib.optionalAttrs (!fromSource) { sourceProvenance = [ lib.sourceTypes.binaryNativeCode ]; };
  }
  // (
    if fromSource then
      {
        src = fetchFromGitHub {
          inherit (sources.src)
            owner
            repo
            rev
            hash
            ;
        };
        nativeBuildInputs = [ zig ];
        buildPhase = ''
          runHook preBuild
          export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
          zig build -Doptimize=ReleaseFast ${zigTarget}
          runHook postBuild
        '';
      }
    else
      {
        src = fetchurl { inherit (binary) url hash; };
        sourceRoot = ".";
        dontBuild = true;
        dontStrip = true;
        dontFixup = true;
      }
  )
)
