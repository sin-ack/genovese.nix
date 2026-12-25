load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

def _verify_test_impl(ctx):
    greeting = ctx.attr.flag[BuildSettingInfo].value
    if greeting != "hello-from-rc":
        fail("expected greeting 'hello-from-rc', got: " + greeting)

    out = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(out, "#!/bin/sh\nexit 0\n", is_executable = True)
    return [DefaultInfo(executable = out)]

verify_test = rule(
    implementation = _verify_test_impl,
    attrs = {
        "flag": attr.label(mandatory = True),
    },
    test = True,
)
