def _upstream_repo_impl(rctx):
    res = rctx.execute(["sh", "-c", "printf 'hello-from-upstream'"])
    if res.return_code != 0:
        fail("upstream execute failed: " + res.stderr)
    rctx.file("BUILD.bazel", 'exports_files(["value.txt"])\n')
    rctx.file("value.txt", res.stdout)

_upstream_repo = repository_rule(
    implementation = _upstream_repo_impl,
)

def _downstream_repo_impl(rctx):
    # Execution-time cross-repo read: downstream cannot be materialized until
    # upstream is materialized and pinned in the partial vendor dir.
    val = rctx.read(Label("@upstream//:value.txt"))
    rctx.file("BUILD.bazel", 'exports_files(["result.txt"])\n')
    rctx.file("result.txt", val + "-and-downstream\n")

_downstream_repo = repository_rule(
    implementation = _downstream_repo_impl,
)

def _repos_ext_impl(module_ctx):
    _upstream_repo(name = "upstream")
    _downstream_repo(name = "downstream")
    return module_ctx.extension_metadata(reproducible = True)

repos_ext = module_extension(implementation = _repos_ext_impl)
