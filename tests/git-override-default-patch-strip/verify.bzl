def _verify_test_impl(ctx):
    os_build = [f for f in ctx.files.srcs if f.basename == "BUILD"][0]
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        "#!/usr/bin/env bash\nset -euo pipefail\n" +
        'grep -qx "# patched-with-default-p0" "{os_build}"\n'.format(
            os_build = os_build.short_path,
        ),
        is_executable = True,
    )
    runfiles = ctx.runfiles(files = [os_build])
    return [DefaultInfo(executable = script, runfiles = runfiles)]

verify_test = rule(
    implementation = _verify_test_impl,
    test = True,
    attrs = {
        "srcs": attr.label(mandatory = True),
    },
)
