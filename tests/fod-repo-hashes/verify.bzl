def _verify_test_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        out,
        """#!/bin/sh
set -eu
grep -q 'name = "bazel_skylib"' "{downloaded}"
""".format(downloaded = ctx.file.downloaded.short_path),
        is_executable = True,
    )
    return [
        DefaultInfo(
            executable = out,
            runfiles = ctx.runfiles(files = [ctx.file.downloaded]),
        ),
    ]

verify_test = rule(
    implementation = _verify_test_impl,
    attrs = {
        "downloaded": attr.label(allow_single_file = True, mandatory = True),
    },
    test = True,
)
