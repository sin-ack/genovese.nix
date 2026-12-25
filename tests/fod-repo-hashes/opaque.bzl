# Opaque repo rule whose download URL is hardcoded inside the Starlark rule
# (not exposed in attributes), exercising genovese.bazelVendor's per-repo FOD
# escape hatch (`repoHashes`) end-to-end including bwrap /etc mounts and
# writable FOD repository caches.
def _opaque_repo_impl(rctx):
    rctx.download(
        url = "https://bcr.bazel.build/modules/bazel_skylib/1.7.1/MODULE.bazel",
        output = "downloaded.bazel",
    )
    rctx.file("BUILD.bazel", 'exports_files(["downloaded.bazel"])\n')

_opaque_repo = repository_rule(
    implementation = _opaque_repo_impl,
    attrs = {},
)

def _opaque_ext_impl(mctx):
    _opaque_repo(name = "opaque_repo")
    return mctx.extension_metadata(reproducible = True)

opaque_ext = module_extension(implementation = _opaque_ext_impl)
