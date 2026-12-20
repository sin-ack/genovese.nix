def _verify_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(
        script,
        "#!/usr/bin/env bash\nset -euo pipefail\n" +
        'test -f "{plain}"\n'.format(plain = ctx.file.plain.short_path) +
        'grep -qx "patched-by-cmd" "{patched}"\n'.format(patched = ctx.file.patched.short_path),
        is_executable = True,
    )
    runfiles = ctx.runfiles(files = [ctx.file.plain, ctx.file.patched])
    return [DefaultInfo(executable = script, runfiles = runfiles)]

verify_test = rule(
    implementation = _verify_test_impl,
    test = True,
    attrs = {
        "plain": attr.label(allow_single_file = True, mandatory = True),
        "patched": attr.label(allow_single_file = True, mandatory = True),
    },
)
