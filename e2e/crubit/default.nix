{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchFromGitHub {
    owner = "google";
    repo = "crubit";
    rev = "6a26157c9237da269a6a81ce554cf306ee737a04";
    hash = "sha256-UwpEww5crd7Gzhp994eehPIeWwfdL1Ug6Sc4A0JcDB4=";
  };

  # Crubit's toolchains_llvm compiles against host /usr/include and /usr/lib
  # (without a sysroot), and LLVM's bundle_resources invokes `env python3`.
  g = (genovese.fromBazelversionFile "${src}/.bazelversion").configure {
    unhermeticNativeBuildInputs =
      pkgs:
      with pkgs;
      [ python3 ]
      ++ lib.optionals pkgs.stdenv.buildPlatform.isLinux [
        glibc
        glibc.dev
        linuxHeaders
        stdenv.cc.cc.lib
      ];
  };

  target = "//rs_bindings_from_cc:rs_bindings_from_cc";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
    pkgs.python3
  ];
in
g.lib.bazelBuild {
  name = "crubit-rs-bindings-from-cc";
  inherit pkgs src target;
  meta.mainProgram = "rs_bindings_from_cc";
  buildInputs = [ pkgs.zlib ];
  nativeBuildInputs = commonNativeBuildInputs;
  # Clang's layering_check resolves /usr/include symlinks to /nix/store paths
  # outside the toolchain's modulemap.
  bazelCommonArgs = [
    "--features=-layering_check"
    "--host_features=-layering_check"
  ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    maxAttempts = 20;

    # rules_python's pycache symlinks embed the workspace root, which changes
    # when vendoring directly from a Nix store path.
    # On Darwin, prefer the Nix-provided python3 over the system one for repo rules.
    bazelCommonArgs = [
      "--repo_env=RULES_PYTHON_PYCACHE_DIR=/dev/null"
    ]
    ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ "--repo_env=PATH" ];

    materializers = [
      (g.contrib.materializers.rules_rust {
        rulesRustVersion = "0.74.0";
        cargoBazelSha256 = {
          x86_64-linux = "460522ed30a4ccc843cf6a91f1b17a98ef1e6447739fb8d07d532f7013512dbd";
          aarch64-linux = "df70da576a7227ef9aaf5334537c5c51fc3d0fdae12a065e123e9f41a3ad7d9f";
          aarch64-darwin = "53f6b548a29b2b4cceaf131824ff28489dfc8437ab9f5eb96fdc8500eb531a64";
        };
      })
    ];
    repoHashes = {
      "+crubit_toolchains+llvm-raw" = "sha256-32BlhBTS3ulyIrZz2/bWCXPduGds0OP8gCOC1PELA5c=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "+crubit_toolchains+llvm_toolchain_llvm" = "sha256-pB8CVHhPG92xETkSh5j6sYIfLoemzRcEnu8pnFa80tM=";
        "+crubit_toolchains+rust_linux_x86_64__x86_64-unknown-linux-gnu__nightly_tools" =
          "sha256-5sNy+SnnKM6U+BI1xKty2nhEr22jjWMtNPY9z4DKM/c=";
        "+crubit_toolchains+rustfmt_nightly-2026-09-29__x86_64-unknown-linux-gnu_tools" =
          "sha256-74zb4BlQNtz6OnN88pP+XtZH9IfjwTJIIeNpga5tJ6o=";
        "rules_python++python+python_3_11_x86_64-unknown-linux-gnu" =
          "sha256-cY9WzUPcpEI9RKbWy3421npsXaocaRvXW1C/HN5YSE0=";
        "rules_rust++rust_host_tools+rust_host_tools" =
          "sha256-1xUn+475omgndng4/dZlJ/PAv5wuYluMwGZvSJwFGQc=";
      };
      aarch64-linux = {
        "+crubit_toolchains+llvm_toolchain_llvm" = "sha256-Z0YMi4t8PFqmKqV9Rsd8GeAAp3/XWIVXuyPejJELDQM=";
        "+crubit_toolchains+rust_linux_aarch64__aarch64-unknown-linux-gnu__nightly_tools" =
          "sha256-TvYvjMp+y6vvZlzN5K04YUqbISYKgeGeaE/dofZ3N9w=";
        "+crubit_toolchains+rustfmt_nightly-2026-09-29__aarch64-unknown-linux-gnu_tools" =
          "sha256-TxyltrnHNbSW3uNKYw0XO8H1RJaeLjInH/337sXKR9M=";
        "rules_python++python+python_3_11_aarch64-unknown-linux-gnu" =
          "sha256-uybrckpGDxyu7ziMM3t89H0JuBUC+oC50QoovcEmAQk=";
        "rules_rust++rust_host_tools+rust_host_tools" =
          "sha256-ikWl0Pe68yO9yav+N2jrYLFU2aWzmq9dajZn7STY3gg=";
      };
    };
  };
}
