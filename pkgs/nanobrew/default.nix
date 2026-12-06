# nanobrew, from the prebuilt release binaries (the default).
#
# Versions and hashes are pinned in ./sources.json, which is generated
# by scripts/update-nanobrew.sh. The release binaries only link against
# libSystem (macOS) or are fully static (Linux), so no patching is needed.
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
let
  sources = lib.importJSON ./sources.json;
  inherit (stdenvNoCC.hostPlatform) system;
  binary =
    sources.binaries.${system}
      or (throw "nanobrew: no prebuilt binary for ${system}; use nanobrew-from-source instead");
in
stdenvNoCC.mkDerivation {
  pname = "nanobrew";
  inherit (sources) version;

  src = fetchurl { inherit (binary) url hash; };
  sourceRoot = ".";

  dontConfigure = true;
  dontBuild = true;
  # Upstream ships stripped, signed binaries; leave them untouched.
  dontStrip = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 nb "$out/libexec/nanobrew/nb"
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
    description = "Fast Homebrew alternative written in Zig (prebuilt binary)";
    homepage = "https://github.com/justrach/nanobrew";
    changelog = "https://github.com/justrach/nanobrew/releases/tag/v${sources.version}";
    license = lib.licenses.asl20;
    mainProgram = "nb";
    platforms = builtins.attrNames sources.binaries;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
