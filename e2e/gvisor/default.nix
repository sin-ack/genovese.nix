{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "google";
    repo = "gvisor";
    rev = "5b39b1a8d9b259c3bae389fa3b323c35260460a4";
    hash = "sha256-y7sP3vibLajW8CkSYX2tyA6SU3yIfVpda7JmsbX6DYc=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "gvisor-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';

  g = (genovese.fromBazelversionFile "${upstreamSrc}/.bazelversion").configure {
    bazelBuildArgs = [ "--workspace_status_command=true" ];
  };

  target = "//runsc:runsc";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ];
in
g.lib.bazelBuild {
  name = "gvisor-runsc";
  inherit pkgs src target;
  meta.mainProgram = "runsc";
  nativeBuildInputs = commonNativeBuildInputs;
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    materializers = [
      (g.contrib.materializers.rules_go {
        goModCacheHash = "sha256-epQwpBzVXwBH1pxtugu30UcMSVXPMpma4FY28UKp3IQ=";
      })
    ];
    repoHashes = {
      "gazelle++go_deps+co_honnef_go_tools" = "sha256-i0eeVS4XpOiJtybh4Kgqp8Mg383P+mhcx4vnNpjC98M=";
      "gazelle++go_deps+in_gopkg_yaml_v2" = "sha256-5cpXZ2zSrW1nNoXp4NFwbtQRayzxq6J4QNMTToINsyI=";
      "gazelle++go_deps+org_golang_x_exp_typeparams" =
        "sha256-xRGLwWL9rgmKxErpT5A5vCky2fIWyLg2+rNaEr3p6pM=";
      "llvm++llvm+llvm-project" = "sha256-gOBByfdZ6QE4//mn362zP3uP7qSOq4psP4DHHPICrgA=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "bazel_lib++toolchains+copy_to_directory_linux_amd64" =
          "sha256-PhnxN9NORgDtlZtsOZNp5ASzWfUCz+fnFPhp5Os6xb0=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-WHJsoA6Ld+ccymp+xufJpNvJeeJB5JRSmlTZAIsoLL0=";
        "bazel_lib++toolchains+spawn_binary_linux_amd64" =
          "sha256-kyLOpqmk2h4rMhuW38iSRxwiAttom82aVSaWOllwLSs=";
        "protobuf++protoc+prebuilt_protoc.linux_x86_64" =
          "sha256-Ip+AGvLxccIzJ6slQr38sbXce6QC2/mnI6kRH26XvbA=";
      };
      aarch64-linux = {
        "bazel_lib++toolchains+copy_to_directory_linux_arm64" =
          "sha256-c3K7Hht7RyWaXhCIx7HLy1Ds+XfTYdabcZ2ACm9sJOU=";
        "bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-ozoEb3YS8SzU+z+/O85GELf1p8xSpvwqPsZ1ttqD+bo=";
        "bazel_lib++toolchains+spawn_binary_linux_arm64" =
          "sha256-MQtvLJYRofkcQpU6HgXeuHWFsJIcrpOXl7nrKlXFtb4=";
        "protobuf++protoc+prebuilt_protoc.linux_aarch_64" =
          "sha256-NMlwSpl7AoNP/uK12m7t9d6BzHtL+BLDydBwCOX8jyU=";
      };
    };
  };
}
