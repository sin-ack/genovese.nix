load("@ext_b_skylib//lib:versions.bzl", "versions")

def _result_repo_impl(rctx):
    rctx.file("BUILD.bazel", 'exports_files(["parsed.txt"])\n')
    rctx.file("parsed.txt", rctx.attr.value + "\n")

_result_repo = repository_rule(
    implementation = _result_repo_impl,
    attrs = {
        "value": attr.string(mandatory = True),
    },
)

def _ext_a_impl(module_ctx):
    _result_repo(
        name = "ext_a_result",
        value = str(versions.parse("4.5.6")),
    )
    return module_ctx.extension_metadata(reproducible = True)

ext_a = module_extension(implementation = _ext_a_impl)
