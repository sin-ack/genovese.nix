{
  pkgs,
  genovese,
}:
let
  upstreamSrc = pkgs.fetchFromGitHub {
    owner = "google";
    repo = "dagger";
    rev = "6878a498ede74a3515334bad9d70df0999521883";
    hash = "sha256-6VUnjwY5ujrc/f7Y0LLnRXoR1+u6M62eoNZzUXxpbWg=";
  };

  # Upstream does not commit MODULE.bazel.lock.
  src = pkgs.runCommand "dagger-src" { } ''
    cp -r "${upstreamSrc}" "$out"
    chmod u+w "$out"
    cp "${./MODULE.bazel.lock}" "$out/MODULE.bazel.lock"
  '';

  # Upstream pins Bazel 8.5.0, which lacks `bazel mod show_repo --output=streamed_jsonproto`;
  # Bazel 8.8.2 supports it and materializes all pinned rules_jvm_external Maven JARs
  # via the built-in httpFile materializer.
  g = genovese.fromBazelVersion "8.8.2";

  target = "//dagger-compiler/main/java/dagger/internal/codegen:processor";
  commonNativeBuildInputs = [
    pkgs.stdenv.cc
  ]
  ++ pkgs.lib.optionals pkgs.stdenv.buildPlatform.isDarwin [ pkgs.cctools.libtool ];
in
g.lib.bazelBuild {
  name = "dagger-processor";
  inherit pkgs src target;
  nativeBuildInputs = commonNativeBuildInputs;
  vendorDir = g.lib.bazelVendor {
    inherit pkgs src;
    targets = [ target ];
    nativeBuildInputs = commonNativeBuildInputs;

    repoHashes = {
      "rules_kotlin++rules_kotlin_extensions+com_github_google_ksp" =
        "sha256-nJXmkjrcPXsZL5MkEFlMq1+UbRfOi5R8eKs+QOuXWWU=";
      "rules_kotlin++rules_kotlin_extensions+com_github_jetbrains_kotlin_git" =
        "sha256-DqLmWh+vRVFlCkApqP10s+Z+wLtoiy0cXbOos54o2S8=";
    };
    perSystemRepoHashes = {
      x86_64-linux = {
        "rules_python++python+python_3_11_x86_64-unknown-linux-gnu" =
          "sha256-q0QncW/hqasCFcTnuecmeBTLIpSz/UYxLMdbr8k91xU=";
      };
      aarch64-linux = {
        "rules_python++python+python_3_11_aarch64-unknown-linux-gnu" =
          "sha256-EmQ06aCX7qP06DV0wn7kKKQ+V/DgodEOA6ke7mNnM04=";
      };
    };
  };
}
