def _verify_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        "#!/usr/bin/env bash\nset -euo pipefail\n" +
        'grep -qx "hello-from-upstream-and-downstream" "{result}"\n'.format(
            result = ctx.file.result.short_path,
        ),
        is_executable = True,
    )
    runfiles = ctx.runfiles(files = [ctx.file.result])
    return [DefaultInfo(executable = script, runfiles = runfiles)]

verify_test = rule(
    implementation = _verify_test_impl,
    test = True,
    attrs = {
        "result": attr.label(allow_single_file = True, mandatory = True),
    },
)
