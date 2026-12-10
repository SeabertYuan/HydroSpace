# HydroSpace from the signed GitHub release. See dev-docs/hydrospace-nix-release.md
# The app is not built from source: that needs full Xcode (unfree) and a newer Swift than nixpkgs has.
# Same approach as nixpkgs' `aerospace`.
{
  lib,
  stdenvNoCC,
  fetchurl,
  unzip,
  installShellFiles,
  versionCheckHook,
  # nix/release.json is updated by the bump PR of .github/workflows/release.yml
  release ? lib.importJSON ./release.json,
  # Override to test a locally built zip: `hydrospace.override { src = ./HydroSpace-v0.1.0.zip; release.version = "0.1.0"; }`
  src ?
    if release.url == null then
      throw "HydroSpace hasn't been released yet (nix/release.json is empty)"
    else
      fetchurl { inherit (release) url hash; },
}:
let
  appName = "HydroSpace.app";
in
stdenvNoCC.mkDerivation {
  pname = "hydrospace";
  inherit (release) version;
  inherit src;

  strictDeps = true;
  nativeBuildInputs = [
    unzip
    installShellFiles
  ];

  # The binaries are signed with the HydroSpace certificate. Stripping (or any other Mach-O rewrite) breaks the
  # signature, and then macOS forgets the Accessibility permission
  dontStrip = true;
  dontPatchShebangs = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/Applications $out/bin
    cp -R ${appName} $out/Applications/
    cp bin/hydrospace $out/bin/
    installManPage manpage/*
    installShellCompletion --bash shell-completion/bash/hydrospace
    installShellCompletion --fish shell-completion/fish/hydrospace.fish
    installShellCompletion --zsh shell-completion/zsh/_hydrospace
    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  meta = {
    description = "i3-like tiling window manager for macOS (a fork of AeroSpace)";
    homepage = "https://github.com/SeabertYuan/HydroSpace";
    license = lib.licenses.mit;
    mainProgram = "hydrospace";
    platforms = [ "aarch64-darwin" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
