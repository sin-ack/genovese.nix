def _verify_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        "#!/usr/bin/env bash\nset -euo pipefail\n" +
        'grep -q \'name = "cfg-if"\' "{cargo_toml}"\n'.format(cargo_toml = ctx.file.cargo_toml.short_path),
        is_executable = True,
    )
    return [
        DefaultInfo(
            executable = script,
            runfiles = ctx.runfiles(files = [ctx.file.cargo_toml]),
        ),
    ]

verify_test = rule(
    implementation = _verify_test_impl,
    attrs = {
        "cargo_toml": attr.label(allow_single_file = True, mandatory = True),
    },
    test = True,
)
