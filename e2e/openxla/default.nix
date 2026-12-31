{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "openxla";
    repo = "xla";
    rev = "3707f1b437f5a122e5cab1fa3269856f005a0b4c";
    hash = "sha256-XAlEG77+MhJKhreHgsT02kV77GCc7aBJ8wzLkrJXt2s=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "openxla-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';

  g = (genovese.fromBazelversionFile "${upstreamSrc}/.bazelversion").configure {
    bazelCommonArgs = [
      "--experimental_repo_remote_exec"
      "--repo_env=USE_HERMETIC_CC_TOOLCHAIN=0"
    ];
    bazelBuildArgs = [
      "--config=clang_local"
      "--config=monolithic"
    ]
    # OpenXLA uses C++17 aligned allocation, which requires macOS >= 10.13
    # (apple_support defaults to 10.11).
    ++ lib.optionals pkgs.stdenv.buildPlatform.isDarwin [
      "--macos_minimum_os=14.0"
      "--host_macos_minimum_os=14.0"
    ];
  };

  target = "//xla/tools:show_signature";
  commonNativeBuildInputs = [
    pkgs.llvmPackages.clang
    pkgs.python3
    pkgs.which
  ];
in
g.lib.bazelBuild {
  name = "openxla-show-signature";
  inherit pkgs src target;
  meta.mainProgram = "show_signature";
  nativeBuildInputs = commonNativeBuildInputs;
  bazelCommonArgs = [
    "--config=clang_local"
    "--config=monolithic"
  ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    repoHashes = {
      "+llvm_extension+llvm_xz" = "sha256-L8wBowHcHj3zqE1PveZa5Gz6baGmY2mXQLvyneaZYTY=";
      "+third_party_ext+eigen_archive" = "sha256-6sqEcCYm5fySS2ZvGt3uzORoQJXq9Tle98Li6vXDN4k=";
      "+third_party_ext+farmhash_archive" = "sha256-/tYrgdHw7DYzZTtr3LmUbBozwJNyaC9hA7pcqo6NTe4=";
      "+third_party_ext+highwayhash" = "sha256-oKRl3oZzvlpbYkVbvn0h22qT9PmIY+3muomVGLTlCUY=";
      "+third_party_ext+hwloc" = "sha256-9unyC6dFGzUqJuc2Lt5VuXzz/CiVwjCdqXi2ZYYYED0=";
      "+third_party_ext+llvm-raw" = "sha256-VsFF9N/D7b41qOGC5D/Botf01lQzA8+a0kkfTXQ0K3Q=";
      "+third_party_ext+ml_dtypes_py" = "sha256-cB4CzRoYjetJK1QENWTq1zzZV/XvWyQV4FuFAJMSp34=";
      "+third_party_ext+net_zstd" = "sha256-HhR6txuyrIkxPg4ls6nHA7ci0PX5RPxMWBLq/SaWnis=";
      "+third_party_ext+org_brotli" = "sha256-oPw2Yq2hEVO7/e0U1Tk8GsEpBJ5/JfLdVQM+jFNCSBU=";
      "+third_party_ext+riegeli" = "sha256-/BhVuNHjuKSaQtlgoYl4SKTZkkLKyL7gMj5m0w3+wNc=";
    };
  };
}
