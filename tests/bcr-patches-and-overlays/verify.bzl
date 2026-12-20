load("@bazel_skylib//:genovese_marker.bzl", "GENOVESE_PATCHED")
load("@bazel_skylib//lib:versions.bzl", "versions")

def _verify_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        "#!/usr/bin/env bash\nset -euo pipefail\n" +
        'test "{marker}" = "patch-applied-ok"\n'.format(marker = GENOVESE_PATCHED) +
        'test "{parsed}" = "(1, 2, 3)"\n'.format(parsed = str(versions.parse("1.2.3"))),
        is_executable = True,
    )
    return [DefaultInfo(executable = script)]

verify_test = rule(
    implementation = _verify_test_impl,
    test = True,
)
