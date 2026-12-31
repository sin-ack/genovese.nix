# Bazel, in addition to just glibc, needs a couple other libraries to work:
#
# - libstdc++ since the client links against it dynamically,
# - zlib because the embedded JVM wants it.
#
# We're in a bit of a complicated situation here because we want to support
# different setups:
# - NixOS where we can just pull in the libraries from Nixpkgs and they'll work
#   fine.
# - Non-NixOS where we want to supply known-good versions of the libraries, but
#   can't pull in glibc (because if we pull in a too-new glibc, the system
#   libraries will break).  However, if we leave the glibc alone and pull in the
#   libraries above naively, they too will break because they will have been
#   built against a glibc that is too new for the system.
#
# To solve this, we build the libraries against a very old glibc (2.17) so that
# they will work on any system and provide those to Bazel, so it works fine on
# all systems.
{ }:
{
  # Nixpkgs package set to use for the runtime libraries.
  pkgs,
}:
let
  glibcVersion = "2.17";

  glibc' = pkgs.glibc.overrideAttrs (super: {
    version = glibcVersion;

    src = pkgs.fetchurl {
      url = "mirror://gnu/glibc/glibc-${glibcVersion}.tar.xz";
      hash = "sha256-aRTjN0AeDgreI2lOGyxSpfCeTtoycMZ+fDupOom1sj4=";
    };

    # Patches in Nixpkgs are written against the latest glibc version and won't
    # apply to 2.17.
    patches = [
      ../patches/glibc-2.17-configure-versions.patch
      ../patches/glibc-2.17-make-4.4.patch
      ../patches/glibc-2.17-aarch64-dl-machine.patch
    ];
    postPatch = "";

    configureFlags =
      # Static PIE support only arrived in glibc 2.27.
      (builtins.filter (flag: flag != "--enable-static-pie") super.configureFlags)
      # GCC 16 warns about some constructs, which are then rejected by `-Werror`.
      ++ [ "--disable-werror" ];

    env = super.env // {
      # GCC 14 made implicit `int`, implicit function declarations and
      # similar pre-C99 constructs errors.  glibc 2.17 and its configure
      # probes predate that and use them freely.
      NIX_CFLAGS_COMPILE = "-fpermissive";
    };

    # The bootstrap gettext has no iconv and can't convert the translations,
    # which the sysroot doesn't need anyway.  `:` is what glibc's configure
    # falls back to when there is no msgfmt at all.
    makeFlags = (super.makeFlags or [ ]) ++ [ "MSGFMT=:" ];

    # The usual outputs from glibc are separated into various parts for headers,
    # runtime libraries, tools etc.  The sysroot we provide is a single tree
    # with `include` and `lib`, since it won't have a runtime-only component.
    outputs = [ "out" ];

    separateDebugInfo = false;

    postConfigure =
      (super.postConfigure or "")
      +
      # bash
      ''
        makeFlagsArray+=(
          "bindir=$out/bin"
          "sbindir=$out/bin"
          "rootsbindir=$out/bin"
        )
      '';

    # We include only the post-install actions relevant for building the
    # sysroot.
    postInstall =
      # bash
      ''
        # Some kernel headers are exposed as part of glibc's headers as well.
        for header in ${pkgs.linuxHeaders}/include/*; do
          if [[ "$(basename "$header")" != scsi ]]; then
            ln -s "$header" $out/include/
          fi
        done

        rm -rf $out/etc/ld.so.cache $out/var
        if test -n "$is64bit"; then
          ln -s lib $out/lib64
        fi
      '';
  });

  # Construct a new stdenv with our older glibc so we can build packages against
  # it.
  bintools' = pkgs.wrapBintoolsWith {
    bintools = pkgs.binutils-unwrapped;
    libc = glibc';
  };
  cc' = pkgs.wrapCCWith {
    cc = pkgs.gcc-unwrapped;
    libc = glibc';
    bintools = bintools';
  };
  stdenv' = pkgs.overrideCC pkgs.stdenv cc';

  # postFixup hook that:
  # - Checks that no symbol greater than those defined in glibcVersion is set.
  # - Removes the rpath from libraries so that they don't depend on glibc 2.17
  #   at runtime.
  mkCheckLibraries =
    {
      referenceLib,
      libraries,
    }:
    let
      inherit (pkgs) lib stdenv;
      readelf = lib.getExe' stdenv.cc.bintools "readelf";
      patchelf = lib.getExe pkgs.pkgsBuildBuild.patchelf;
      removeReferencesTo = lib.getExe pkgs.pkgsBuildBuild.removeReferencesTo;
    in
    ''
      for library in ${lib.escapeShellArgs libraries}; do
        resolved="$(readlink -f "$out/lib/$library")"
        ${patchelf} --remove-rpath "$resolved"
        ${removeReferencesTo} -t ${glibc'} "$resolved"
      done

      # A symbol version above the sysroot's glibc, or an ABI other than
      # Nixpkgs', would make the wrapper fail on the host instead of here,
      # where it is obvious.
      maxGlibcVersion() {
        ${readelf} --version-info "$1" |
          sed -n 's/.*Name: GLIBC_\([0-9.]*\).*/\1/p' | sort -uV | tail -n 1
      }
      definedVersions() {
        ${readelf} --version-info "$1" |
          sed -n '/^Version definition section/,/^Version needs section/p' |
          sed -n 's/.*Name: \([^ ]*\).*/\1/p' | sort -u
      }

      for library in ${lib.escapeShellArgs libraries}; do
        libraryVersion="$(maxGlibcVersion "$out/lib/$library")"
        if [[ "$(printf '%s\n${glibcVersion}\n' "$libraryVersion" | sort -V | tail -n 1)" != ${glibcVersion} ]]; then
          echo "$library asks for GLIBC_$libraryVersion, newer than the sysroot" >&2
          exit 1
        fi
      done

      for library in ${lib.escapeShellArgs libraries}; do
        diff -u \
          <(definedVersions ${referenceLib}/lib/$library) \
          <(definedVersions $out/lib/$library)
      done
    '';

  # libstdc++ and gcc_s built against the above glibc, so they will work on any
  # system.
  gccRuntime =
    let
      inherit (pkgs) lib stdenv;
      inherit (pkgs.gcc.cc) version src patches;

      dynamicLinker = baseNameOf stdenv.cc.bintools.dynamicLinker;

      # NOTE: The target libraries are compiled and linked by the compiler this
      #       derivation builds, which otherwise searches the host's directories.
      #       These flags instead point it at the old C library.
      #
      #       libstdc++'s configure also runs the programs it builds which would
      #       break, so the rpath is needed as well.
      makeFlags = [
        "MAKEINFO=true"
        "FLAGS_FOR_TARGET=-B${glibc'}/lib"
        "LDFLAGS_FOR_TARGET=-L${glibc'}/lib -Wl,-rpath,${glibc'}/lib -Wl,--dynamic-linker=${glibc'}/lib/${dynamicLinker}"
      ];
    in
    stdenv.mkDerivation {
      pname = "genovese-bazel-gcc-runtime";
      inherit version src patches;

      nativeBuildInputs = [
        pkgs.flex
        pkgs.gnum4
        pkgs.texinfo
      ];
      buildInputs = [
        pkgs.gmp
        pkgs.mpfr
        pkgs.libmpc
        pkgs.isl_0_20
        pkgs.zlib
      ];

      # As in Nixpkgs' GCC: the source version we're using predates
      # `-Werror=format-security` and will fail to compile when it's passed with
      # a newer compiler.
      hardeningDisable = [
        "format"
        "stackclashprotection"
      ];

      configureFlags = [
        "--enable-languages=c,c++"
        "--disable-bootstrap"
        "--disable-multilib"
        "--disable-nls"
        "--disable-libcc1"
        "--disable-libstdcxx-pch"
        "--enable-__cxa_atexit"
        "--enable-long-long"
        "--enable-threads=posix"
        "--enable-shared"
        "--enable-static"
        "--enable-default-pie"
        "--with-system-zlib"
        "--without-included-gettext"
        "--with-gmp-include=${lib.getDev pkgs.gmp}/include"
        "--with-gmp-lib=${lib.getLib pkgs.gmp}/lib"
        "--with-mpfr-include=${lib.getDev pkgs.mpfr}/include"
        "--with-mpfr-lib=${lib.getLib pkgs.mpfr}/lib"
        "--with-mpc=${pkgs.libmpc}"
        "--with-isl=${pkgs.isl_0_20}"
        # Compile and link everything that is built for the target (the
        # libraries we extract) against the above glibc.  Note that
        # `--with-sysroot' cannot be used here: it prefixes this absolute
        # header directory with the sysroot as well, and GCC's own `<limits.h>'
        # then fails to find the C library's copy through `#include_next'.
        # Nixpkgs points the directory at the library set directly and passes
        # the matching flags for the target libraries instead.
        "--with-native-system-header-dir=${glibc'}/include"
      ];

      # GCC's configure wants an out-of-tree build directory.
      preConfigure = ''
        mkdir build
        cd build
        configureScript="$(pwd)/../configure"
      '';

      inherit makeFlags;

      enableParallelBuilding = true;

      buildPhase =
        # bash
        ''
          runHook preBuild
          make "-j''${NIX_BUILD_CORES:-1}" ${lib.escapeShellArgs makeFlags} all-gcc
          make "-j''${NIX_BUILD_CORES:-1}" ${lib.escapeShellArgs makeFlags} all-target-libgcc
          make "-j''${NIX_BUILD_CORES:-1}" ${lib.escapeShellArgs makeFlags} all-target-libstdc++-v3
          make "-j''${NIX_BUILD_CORES:-1}" ${lib.escapeShellArgs makeFlags} all-target-libatomic
          runHook postBuild
        '';

      installPhase = ''
        runHook preInstall

        libstdcxx="$(find . -type f -name 'libstdc++.so.6.[0-9]*' -not -name '*-gdb.py' -print -quit)"
        libgcc_s="$(find . -type f -name 'libgcc_s.so.1' -print -quit)"
        libatomic="$(find . -type f -name 'libatomic.so.1.[0-9]*' -print -quit)"

        mkdir -p $out/lib
        install -m755 "$libstdcxx" $out/lib/
        install -m755 "$libgcc_s" $out/lib/
        install -m755 "$libatomic" $out/lib/

        libstdcxxName="$(basename "$libstdcxx")"
        ln -s "$libstdcxxName" $out/lib/libstdc++.so.6
        ln -s "$libstdcxxName" $out/lib/libstdc++.so

        libatomicName="$(basename "$libatomic")"
        ln -s "$libatomicName" $out/lib/libatomic.so.1
        ln -s "$libatomicName" $out/lib/libatomic.so

        runHook postInstall
      '';

      postFixup = mkCheckLibraries {
        referenceLib = pkgs.gcc.cc.lib;
        libraries = [
          "libstdc++.so.6"
          "libgcc_s.so.1"
          "libatomic.so.1"
        ];
      };

      disallowedReferences = [ glibc' ];

      meta = {
        description = "libstdc++ and libgcc_s built against glibc ${glibcVersion} for Bazel";
        inherit (pkgs.gcc.cc.meta) platforms;
      };
    };

  zlib = (pkgs.zlib.override { stdenv = stdenv'; }).overrideAttrs (super: {
    postFixup =
      (super.postFixup or "")
      + mkCheckLibraries {
        referenceLib = pkgs.zlib;
        libraries = [ "libz.so.1" ];
      };

    disallowedReferences = (super.disallowedReferences or [ ]) ++ [ glibc' ];
  });
in
pkgs.buildEnv {
  name = "genovese-bazel-runtime-libraries";
  paths = [
    # Java needs zlib so it can unpack JARs.
    zlib
    # The Bazel launcher links libstdc++ and libgcc_s.
    gccRuntime
  ];
  pathsToLink = [ "/lib" ];
}
