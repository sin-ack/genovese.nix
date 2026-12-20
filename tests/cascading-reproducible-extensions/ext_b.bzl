load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")

def _ext_b_impl(module_ctx):
    http_archive(
        name = "ext_b_skylib",
        integrity = "sha256-bnjw5X3iaAH29WT6fEpI3Is2hz5BYlepK7sJN+6shEY=",
        urls = ["https://github.com/bazelbuild/bazel-skylib/releases/download/1.8.2/bazel-skylib-1.8.2.tar.gz"],
    )
    return module_ctx.extension_metadata(reproducible = True)

ext_b = module_extension(implementation = _ext_b_impl)
