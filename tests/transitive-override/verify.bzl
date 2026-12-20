def _verify_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        "#!/usr/bin/env bash\nset -euo pipefail\necho ok\n",
        is_executable = True,
    )
    return [DefaultInfo(executable = script)]

verify_test = rule(
    implementation = _verify_test_impl,
    test = True,
)
