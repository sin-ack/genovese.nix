{
  lib,
  stdenvNoCC,
  ndg,
  version ? "dev",
}:
stdenvNoCC.mkDerivation {
  pname = "genovese-docs";
  inherit version;

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../README.md
      ../ndg.toml
      ../release-notes
    ];
  };

  nativeBuildInputs = [ ndg ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    ndg --config-file ndg.toml html --output-dir "$out"

    # NDG 2.10.2 maps README.md to index.html but still emits README.html in
    # the sidebar navigation.
    ln -s index.html "$out/README.html"

    runHook postInstall
  '';

  meta = {
    description = "Documentation for genovese.nix";
  };
}
