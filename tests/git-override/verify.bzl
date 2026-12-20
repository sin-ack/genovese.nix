def _verify_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        "#!/usr/bin/env bash\nset -euo pipefail\n" +
        'test -n "{os_constraint}"\n'.format(os_constraint = str(ctx.attr.os_constraint.label)),
        is_executable = True,
    )
    return [DefaultInfo(executable = script)]

verify_test = rule(
    implementation = _verify_test_impl,
    test = True,
    attrs = {
        "os_constraint": attr.label(default = "@platforms//os:linux"),
    },
)
