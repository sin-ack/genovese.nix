{
  pkgs,
  genovese,
}:
let
  inherit (pkgs) lib;

  src = pkgs.fetchFromGitHub {
    owner = "zml";
    repo = "zml";
    rev = "5816e84561a1dfa314e8cf8c4b5cb136fa549e34";
    hash = "sha256-UaSsgzHQx3dN6qz6Jas/brX2zLgFCeYzKQrkcDxZEx4=";
  };

  g = (genovese.fromBazelversionFile "${src}/.bazelversion").configure {
    bazelBuildArgs = [
      "--workspace_status_command=true"
      "--@zml//platforms:cuda=true"
    ];
  };

  target = "//examples/mnist:mnist";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
    pkgs.git
  ];
in
g.lib.bazelBuild {
  name = "zml-mnist";
  inherit pkgs src target;
  meta.mainProgram = "mnist";
  nativeBuildInputs = commonNativeBuildInputs;
  buildInputs = [
    pkgs.openssl
    pkgs.stdenv.cc.cc.lib
  ];
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;
    extraRepositoryCacheFiles = [
      # NOTE: Keep in sync with https://github.com/zml/zml/blob/main/platforms/cuda/cuda.bzl#L8-L20.
      (pkgs.fetchurl {
        url = "https://developer.download.nvidia.com/compute/cuda/redist/redistrib_13.5.0.json";
        hash = builtins.convertHash {
          hash = "401529e951b845788177f999c0756c520c4d0db1cd4cd05c0a295e331884b596";
          hashAlgo = "sha256";
          toHashFormat = "sri";
        };
      })
      (pkgs.fetchurl {
        url = "https://developer.download.nvidia.com/compute/cudnn/redist/redistrib_9.28.1.json";
        hash = builtins.convertHash {
          hash = "0c579b4897afeeba4e7349beb39f7f91eefd50fb566db79201b5729974d48cc1";
          hashAlgo = "sha256";
          toHashFormat = "sri";
        };
      })
      (pkgs.fetchurl {
        url = "https://developer.download.nvidia.com/compute/nvshmem/redist/redistrib_3.8.0.json";
        hash = builtins.convertHash {
          hash = "5920f88ccae8261083570f740463eddfdf8ad2708d88ebede380ce55d84eaf6c";
          hashAlgo = "sha256";
          toHashFormat = "sri";
        };
      })
    ];
    repoHashes = {
      "+xla+eigen_archive" = "sha256-6sqEcCYm5fySS2ZvGt3uzORoQJXq9Tle98Li6vXDN4k=";
      "+xla+farmhash_archive" = "sha256-/tYrgdHw7DYzZTtr3LmUbBozwJNyaC9hA7pcqo6NTe4=";
      "+xla+highwayhash" = "sha256-oKRl3oZzvlpbYkVbvn0h22qT9PmIY+3muomVGLTlCUY=";
      "+xla+hwloc" = "sha256-9unyC6dFGzUqJuc2Lt5VuXzz/CiVwjCdqXi2ZYYYED0=";
      "+xla+llvm-raw" = "sha256-vLq6mVdcW/MvW1hKMVrCm3CXFnu17BlpfcCo1AqnnI4=";
      "+xla+ml_dtypes_py" = "sha256-cB4CzRoYjetJK1QENWTq1zzZV/XvWyQV4FuFAJMSp34=";
      "+xla+shardy" = "sha256-uJ1VqY4YtY2f2Z+BOBtk4CuSsRpPVSZLGXaZSKcrKXk=";
      "+xla+snappy" = "sha256-WRuKVVT1sjfbPAm60nhfjdcm6vQX+2CHSBWweIjEEHs=";
      "+xla+stablehlo" = "sha256-zZRHSw7kJLp305DQ9L2P/PMSYtcQF0PNdleiM1FLQBE=";
      "+xla+triton" = "sha256-Zq9r62JVmdKjFcO9l7GnOoFE+PljndUhSVgusmOBwrs=";
      "llvm++llvm+llvm-project" = "sha256-gOBByfdZ6QE4//mn362zP3uP7qSOq4psP4DHHPICrgA=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "+cpu_plugin+llvm-libunwind1_linux_amd64" = "sha256-3gUGLPvL/hRHZ3uDNw8fZXQwc0Izs7DXHkPlc7azW2g=";
        "+cuda_packages+cuda_compat_linux_x86_64" = "sha256-wZAbfZIBk8cR26mQJHnjgMYl5LtkMhGW1j/0hWc60Mw=";
        "+cuda_packages+cuda_cudart_linux_x86_64" = "sha256-gi8myfD6Ek8rOJbFVLTi9lqzSMe0SyQh0PqzD16Ho2o=";
        "+cuda_packages+cuda_cupti_linux_x86_64" = "sha256-VB1yFmMgwjcAyKlL8AwXRk3CAqwqAGqnWnX3p1rU3cU=";
        "+cuda_packages+cuda_nvcc_linux_x86_64" = "sha256-4KldNrLJHCD2nsuJanEZtSdUHe8H+gjTFW4zBmnHGaA=";
        "+cuda_packages+cuda_nvrtc_linux_x86_64" = "sha256-bcerqi7wnPgYBM5JPQzoMzgEpqV/LZm/UMRiZj3PKUw=";
        "+cuda_packages+cuda_nvtx_linux_x86_64" = "sha256-a2c8SBBeBymnF3La0G/d1ws1bWEQ23Dld/7FzUgNxN4=";
        "+cuda_packages+cuda_tileiras_linux_x86_64" = "sha256-Rvy4M96ZolGKK05KdxKJhW3qspehF50hze0G8ijzKGQ=";
        "+cuda_packages+cudnn_linux_x86_64" = "sha256-xZghW8oomyaD9khLiT53u8M31n4vub2U8F9y3l9FZTw=";
        "+cuda_packages+libcublas_linux_x86_64" = "sha256-7+7pLMnN5gKOxZhU7IvW/II8peDNOJi6S/CXbAvPv6Q=";
        "+cuda_packages+libcufft_linux_x86_64" = "sha256-AGzkLL6eiZHL4bieZWN57MjQVTYnC+QShgF7/UV5xnc=";
        "+cuda_packages+libcusolver_linux_x86_64" = "sha256-YLUAt39SzjoDD0GPaRqJzOoJBWTB/vS5uGR56a96gvw=";
        "+cuda_packages+libcusparse_linux_x86_64" = "sha256-SvK1Q5UQup8EKDZ2mzDRCeJtGVDG4SKSwEJRfLf9muI=";
        "+cuda_packages+libnvjitlink_linux_x86_64" = "sha256-FKn5gxtdO4c0KnHhUHPmzDS4jXQDGP79HDk9egRpWSw=";
        "+cuda_packages+libnvshmem_linux_x86_64" = "sha256-NCc5nUx6/rIl2jy1/jCqtB9YI55PZ4bIkK9YFhYXHSc=";
        "+cuda_packages+libnvvm_linux_x86_64" = "sha256-F2gy6mXpm5kWds7l06hyZCS/ZiLh7v4q+L9oTbx7/W8=";
        "+cuda_packages+libzml_cuda_linux_amd64" = "sha256-M0DgB8bk01gFKUJFCi8MxKXiQGiJ1eXf5JjaAkrlQd8=";
        "+cuda_packages+llvm-libunwind1_linux_amd64" =
          "sha256-GE/pHrHni+VEChNpGYO8gUEZasgafDC1Zq0L7Q1aSjA=";
        "+cuda_packages+nccl_linux_amd64" = "sha256-WNbusYlbcfM2E7uiX8rcnZrmVH29GLQWyg6Cy6b/LRQ=";
        "+cuda_packages+zlib1g_linux_amd64" = "sha256-e+bdSTemjIGJchYilaCiclfDS5gOWxJJ0cfwJYiamZE=";
        "rules_python++uv+uv" = "sha256-PtXNgzLZZCH3ufjzXKHfZLw1ZAU22CYIXCyF1K4VBT8=";
        "bazel_lib++toolchains+copy_to_directory_linux_amd64" =
          "sha256-N711Oco45Eqk8uPku2mSnFaYso3MNVdiW/VgxZnmj0A=";
        "bazel_lib++toolchains+coreutils_linux_amd64" =
          "sha256-bE3nY3X4o/Ik70p9QqXCV31G46WNGoEUwIkgv+6I5BQ=";
        "bazel_lib++toolchains+spawn_binary_linux_amd64" =
          "sha256-8BeE8MXU/kxqp8Y38sMMryhF5owcZ4lynt0RValhipU=";
        "protobuf++protoc+prebuilt_protoc.linux_x86_64" =
          "sha256-bu4TinJLUIKAC/a9nu48va7uJqAVbfD7kGPE+inWyxE=";
        "rules_zig++zig+zig_0.17.1_x86_64-linux" = "sha256-VTafq7H2JDeZAaKRQ39fXnMpb/6zCYoDIVXyDN22Gls=";
      };
      aarch64-linux = {
        "+cpu_plugin+llvm-libunwind1_linux_arm64" = "sha256-f4NJ1XCNF2mXtmo812mBLQwlOtQFoPrT/lWworEviKg=";
        "+cuda_packages+cuda_compat_linux_sbsa" = "sha256-0DHlJtanfmDsVOCTyLSUpOuWU9ImWm2RD7+eK880h68=";
        "+cuda_packages+cuda_cudart_linux_sbsa" = "sha256-mvn3d0AitYiOgQC8XEv7wBtVvinNl2sH0p/C39uK+iI=";
        "+cuda_packages+cuda_cupti_linux_sbsa" = "sha256-GJ/9jUy0kSH14RZ/zgnO7UsHLjRGzH9OONkIUEHV1Qo=";
        "+cuda_packages+cuda_nvcc_linux_sbsa" = "sha256-2m7QFKgvzYwNNq5ePZb63Wf3NpJfWU1ZKkjh60EIHAU=";
        "+cuda_packages+cuda_nvrtc_linux_sbsa" = "sha256-xP8BRrcnrbHu9nP8OktXcr/thTT6dSb9pXFaGTsXgFw=";
        "+cuda_packages+cuda_nvtx_linux_sbsa" = "sha256-qaDBQu6WmoBtq1ubPVcDLwltFe2VAxIt2ir6ae8ybz4=";
        "+cuda_packages+cuda_tileiras_linux_sbsa" = "sha256-7OJ41eVDpBb8hrgn8GUi8VD+zQCsRYl3U3j9G4UMTBc=";
        "+cuda_packages+cudnn_linux_sbsa" = "sha256-7+Ov5zHioUaoZULbK9K3Jz0UmuRw+szeosuDtW4L2Fw=";
        "+cuda_packages+libcublas_linux_sbsa" = "sha256-64/tKj3Za6GA3wMx/G1bN9vCbUoC29vBgCq9k88KrW0=";
        "+cuda_packages+libcufft_linux_sbsa" = "sha256-KOnw4/0MNh6D6FagtQ86FMbOIN/L1bgwphwXL9Mv+6k=";
        "+cuda_packages+libcusolver_linux_sbsa" = "sha256-vU+32XXKfd6Ngj5nZ1qCBexWWXE5vaE0WGgyjQEmOJ8=";
        "+cuda_packages+libcusparse_linux_sbsa" = "sha256-SqBoAbv4WWH473OFRwKd8qe1xlYpa7G6K4+pqW3j1YU=";
        "+cuda_packages+libnvjitlink_linux_sbsa" = "sha256-3AQVxS3KtIRyk+ACUrDnyZz2FIDBT7CqB6IHkLOMgXI=";
        "+cuda_packages+libnvshmem_linux_sbsa" = "sha256-+ySzQmZmLblomSuCvoZ73cVZggvRgDDQmrx71Cu0si8=";
        "+cuda_packages+libnvvm_linux_sbsa" = "sha256-LLJE9bBTQchv+8ExXzCKOYxcZm1VRxQPiL23wIGQu34=";
        "+cuda_packages+libzml_cuda_linux_arm64" = "sha256-DskDngFyEdAd/0JC1EfsUYMCsacisbDd8sx35TMxPHU=";
        "+cuda_packages+llvm-libunwind1_linux_arm64" =
          "sha256-6+TbvQHFf4rF5FqdROw++sY71XtsPARn65u7SIzptu8=";
        "+cuda_packages+nccl_linux_arm64" = "sha256-tIiCM2bzDJCPXR4YSVAcqOgJhaB/zoDovp9fxFk0Jhg=";
        "+cuda_packages+zlib1g_linux_arm64" = "sha256-fAhzYnOqexLn1f0VwdJshvhIRnOXXU3p9g/avSPOPvU=";
        "bazel_lib++toolchains+copy_to_directory_linux_arm64" =
          "sha256-N2ABuUlrbKi/6EnEopn8KoYz1aXTVSUnIQRPlzIlR3M=";
        "bazel_lib++toolchains+coreutils_linux_arm64" =
          "sha256-dZpnflPFLTpGMr4P1PqNk0cDaxCVWCmUHVeIEXWNqgQ=";
        "bazel_lib++toolchains+spawn_binary_linux_arm64" =
          "sha256-61z1uFqUvBvw2a2KGoZ5RYCyPp3BYsd7t5DoOndkXbI=";
        "protobuf++protoc+prebuilt_protoc.linux_aarch_64" =
          "sha256-NWgrEtywx7QRIF4qIBY+Jvq29CF5a70bsqARC0RFSfA=";
        "rules_zig++zig+zig_0.17.1_aarch64-linux" = "sha256-gYas2doRecX1epfKTeRnapghGI3i8/YLlrMBGUzs3AE=";
      };
    };
    gitOverrideHashes = {
      "https://github.com/iree-org/iree.git@4d4e97d00f099a21f38eeff26f82a6d9e3643a11" =
        "sha256-2xEA3kGugCt42X7dGEm8y/Rtz2sEYzDw2Y+WzQ4d5AU=";
    };
  };
}
