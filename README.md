# genovese.nix

*Fresh, unadulterated Bazel right in your Nix!*

genovese.nix is a library intended to make upstream Bazel compatible
and ergonomic to use with Nix and NixOS.

## Why?

[Bazel] is a hermetic[^1] and incremental build system, with a similar
philosophy to Nix, but taking a different approach to how it packages
artifacts compared to e.g. Nixpkgs.  In particular, instead of supplying
the entire runtime closure all the way down to the libc and dynamic linker
in a non-relocatable store under /nix/store, Bazel instead prefers to
bundle all the required files for an artifact in a relocatable "runfiles"
directory which allows artifacts to be portable, provided that there is
a stable OS ABI (usually libc) that the artifact can rely upon.

Bazel itself is built this way, which makes it compatible with
conventional GNU/Linux distributions.  However, NixOS is a particularly rough
edge case because it defines no OS-level ABI at all, beyond what the
Linux kernel provides: there is no standard libc, and the dynamic linker
is by default stub-ld which refuses to run any programs.  In such a hostile
environment, Bazel cannot run out-of-the-box.

Of course, Nixpkgs does package Bazel too, but there are several problems
with the Nixpkgs-provided Bazel:

- It usually lags behind upstream Bazel releases.
- Nixpkgs packages Bazel as a single version for each major release.
  If your project is currently behind on the current Bazel major version,
  you have to keep Nixpkgs behind or are forced to upgrade your Bazel version
  too.
- Nixpkgs patches Bazel in various ways, some of which break remote cache
  compatibility with upstream Bazel.  In particular, the default shell used
  for certain actions and the PATH variable passed to actions is customized
  to a Nix store path, which is otherwise either the user's PATH or
  (with `--incompatible_strict_action_env`) set to the hardcoded string
  `/usr/bin:/usr/sbin:/bin` which, even if no tools are used from PATH,
  allows the action keys to match and cached artifacts to be used.  Because
  this hardcoded string is customized under Nixpkgs, the Bazel built under
  this scenario gets no cache hits at all.
  
To fix these issues, we fetch upstream Bazel distributions as-is and provide
a lightweight, mostly-transparent sandbox to make Bazel and its built artifacts
work under NixOS and non-NixOS systems alike.

But we're not done quite yet!  While providing Bazel is a good start, *building*
with Bazel can be Nixified as well.  The Nixpkgs-native experience here is not
great, because it is geared towards building published versions of third-party
packages and is therefore not suitable for day-to-day development.

Thus, genovese.nix also provides the following:
- Derivation builders for Bazel, so you can build your artifacts, test them and
  run them directly via Nix.
- An *incremental*, extensible builder for Bazel [Vendor Mode] with Nix-native
  materializers, and automatic repository discovery via fixpointing (see
  [Vendoring](#vendoring) for more details).

With these additions, genovese.nix intends for Bazel to become a first-class
citizen of Nix in the DX department, making Bazel the obvious choice to describe
builds that can be built reproducibly via Nix.
  
[Bazel]: https://bazel.build/
[Bubblewrap]: https://github.com/containers/bubblewrap
[Vendor Mode]: https://bazel.build/external/vendor
[^1]: Well, mostly.  There are still some hermeticity issues, but the
  community is actively working on improving it.

## Showcase

The [`e2e`](./e2e) directory provides various examples of real-world
Bazel repositories that are successfully built with Genovese, including
[**Bazel itself**](./e2e/bazel/default.nix)!

## Roadmap

genovese.nix is under active development, and may have bugs.

It should be generally safe to use the provided Bazel derivations as-is in
e.g. a devshell, as they have been battle-tested for a while, but the
derivation builders are still yet to be tested thoroughly under many
scenarios.

- [x] Hermetic upstream Bazel derivation for NixOS and non-NixOS alike
- [ ] Derivation builders for common use-cases
  - [x] Trivial, dependency-free builds
  - [x] Bazel [Vendor Mode](https://bazel.build/external/vendor) for non-trivial builds
    - [x] Constructing vendor folder in Nix for parallel downloads and granular caching
    - [x] Custom materializers for well-known Bazel crates
      - [x] `rules_rs` crate hub crates
    - [ ] Tool to automatically generate and maintain `repoHashes` for easier adoption
  - [ ] Make vendoring/building extremely fast on Linux with [Horapha](https://github.com/hanwen-flow/horapha) to reuse a warm Bazel with CRIU!
- [ ] Recipe/support for connecting Bazel to a remote cache in derivations (impure)
- [ ] [Nixception](https://github.com/layus/nixception) support - fully pure, cached, incremental Bazel builds in Nix derivations!
  - [ ] Combine the above two to run Bazel builds, purely, on an RBE cluster!!
  
## Supported Versions

Currently, all versions of Bazel 8 and 9 are supported.

> [!IMPORTANT]
> To enable maximum compatibility, genovese.nix includes versions of Bazel
> that have known vulnerabilities, e.g. Java4Shell.  It is not recommended
> to use these versions but you will nevertheless be able to obtain a Bazel
> derivation for these versions.  It is your responsibility to ensure you
> are using an up-to-date version of Bazel.

## Usage

1. Include genovese.nix as an input to your setup:

   - **Flakes:**
     
     ```nix
     # flake.nix
     {
       inputs = {
         # ...
         genovese = {
           url = "github:sin-ack/genovese.nix";
         };
       };
     }
     ```
     
     <!-- TODO: Expose inputs thru tack somehow so .nixpkgs.follows can work -->
 
   - **[tack](https://github.com/manic-systems/tack):** `tack add genovese github:sin-ack/genovese.nix`
   
2. Import the library, and select your preferred Bazel version:

   ```nix
   # Flakes example
   {
     # ...
     
     outputs = {self, ...}@inputs:
     let
       genovese = (import inputs.genovese {}).fromBazelversionFile ./.bazelversion;
       # Optionally, configure the library:
       # genovese = ((import inputs.genovese {}).fromBazelversionFile ./.bazelversion).configure {
       #     bazelCommonArgs = ["--config=nix"];
       #     bazelBuildArgs = ["--jobs=4"];
       # };
     in {
       # ...
     };
   }
   ```
   
3. Use genovese.nix to run your Bazel builds:

   ```nix
   {
     outputs = {self, ...}@inputs:
     let
       pkgsFor = system: import nixpkgs { localSystem = system; };
       genovese = (import inputs.genovese {}).fromBazelversionFile ./.bazelversion;

       src = lib.cleanSource ./.;
     in {
       packages = forAllSystems (system: let
           pkgs = pkgsFor system;
         in {
           my-package = genovese.lib.bazelBuild {
             inherit pkgs src;

             pname = "my-package";
             version = "0.0.0";

             target = "//my/package:target";
             bazelCommonArgs = ["--config=my_config"];
             
             # For any Bazel derivation, you will need a vendor directory.
             # Genovese will automatically discover all your Bazel dependencies
             # and incrementally fetch them.
             #
             # You may want to share the vendor derivation between multiple
             # derivations to make things easier.  By default, the vendor
             # directory is configured to build all targets in the main
             # repository (change this with `targets`).
             vendorDir = genovese.lib.bazelVendor {
               # Tip: If your vendor directory rebuilds too often, try
               # minimizing `src` to only build-relevant files.
               inherit pkgs src;
             };
             
             # If you have tests associated with this target, specify
             # `tests` to automatically run them and fail the package if they
             # don't pass:
             tests = ["//my/package/..."];
             # By default, both the package and tests are built with
             # --compilation_mode=opt to avoid building the graph twice.
             # If you want more detailed stack traces etc. in tests, build
             # the tests only in debug mode:
             #
             # testsCompilationMode = "dbg";
             
             # If your artifact depends on system libraries, specify them here
             # and they will be auto-linked via autoPatchelfHook:
             buildInputs = [
               pkgs.zlib
             ];
             
             meta = {
               description = "My cool package";
               # (Optionally) Set meta.mainProgram to link the executable of the target:
               mainProgram = "package";
             };
           };
         });
     };
   }
   ```

4. (Optional) Provide the Bazel derivation used in your builds as part of your devshell:

   ```nix
   {
     outputs = {self, ...}@inputs:
     let
       pkgsFor = system: import nixpkgs { localSystem = system; };
       genovese = (import inputs.genovese {}).fromBazelversionFile ./.bazelversion;
     in {
       # ...
       
       devShells = forAllSystems (system: let
           pkgs = pkgsFor system;
         in {
           default = pkgs.mkShell {
             packages = [
               (genovese.bazelFor pkgs)
               # ...
             ];
             
             # Your custom shell hook etc. goes here.
           };
         });
     };
   }
   ```

## Vendoring

genovese.nix provides a Bazel vendor directory builder with the following
features:
- **Incrementality.** Rebuilding the vendor directory should reuse existing
  repositories as much as possible.
- **Extensibility.** It should be possible to extend the vendoring
  implementation to further simplify repository generation.

To make incrementality possible, without resorting to a churning lock file and
keeping Bazel as the source of truth, genovese.nix employs the following
approach (more details available in `lib/bazelVendor/default.nix`):

- We first collect all Bazel modules that the root module depends on and make
  them available to `bazel`, which gives us a good "starting guess" on the
  required repositories.
- We call `bazel build --nobuild` on the specified targets.  If Bazel would be
  able to build the given targets without downloading anything, then we have
  successfully collected all needed repositories and finish vendoring.
- Otherwise, we extract information about missing repositories in various ways
  from the Bazel analysis cache, and use it to *materialize* the repositories
  (see [Materialization](#materialization) below for more details, including
  how to extend the behavior with your own materializers).
- We repeat this process until Bazel succeeds or until we reach the maximum
  number of attempts.

Most of the time, this approach will only take a couple attempts before Bazel is
happy, though larger repositories may discover repos incrementally and thus
take a few more attempts.  Regardless, once the vendor directory is constructed
once it won't be rebuilt unless a relevant file changes.

### Materialization

With a naive vendoring approach, we would have to explicitly mark many
repositories with output hashes, which would incur a significant maintenance
burden.  However, Bazel already gives us the necessary information for fetching
from the network on the Nix side.  To utilize this information, genovese.nix
provides the *materializer* abstraction.

A materializer consists of a set of *matchers* (which lets us match against a
well-known repository rule) plus a *materialize* function.  The materializer
can do one of two things:

- Entirely subsume the repository rule by providing a Nix-native implementation.
- Make a `bazel vendor` call avoid requiring an output hash by priming the
  repository cache with the necessary files the repository rule needs.

genovese.nix provides various materializers for Bazel built-in repository rules
by default, and also provides materializers for popular rulesets from the Bazel
community under `contrib.materializers` that you can use.  Add them like so:

``` nix
genovese.lib.bazelBuild {
  pname = "my-package";
  inherit pkgs src;
  # ...

  vendorDir = genovese.lib.bazelVendor {
    inherit pkgs src;
    materializers = [
      (genovese.contrib.materializers.rules_rs {})
      # Other materializers...
    ];
  };
}
```

To implement your own materializer, please consult the documentation of
`materializers` in
[`lib/bazelVendor/default.nix`](./lib/bazelVendor/default.nix).

## Documentation

The project documentation is generated with [NDG](https://github.com/feel-co/ndg).

- Build the static HTML documentation with `nix build .#docs` (Linux only).
- Build the full `master` + per-release site with `./docs/build-site.sh _site`.
- Regenerate the site locally with `ndg html`.

Release notes live under [`release-notes/`](./release-notes). Published
documentation is deployed to
[GitHub Pages](https://sin-ack.github.io/genovese.nix/) for `master` and each
release tag.

## License

This package is licensed under the MIT (Expat) license.  See [LICENSE](./LICENSE) for details.
