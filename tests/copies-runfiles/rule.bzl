_TEMPLATE = """\
#!/usr/bin/env bash

# --- begin runfiles.bash initialization v3 ---
# Copy-pasted from the Bazel Bash runfiles library v3.
set -uo pipefail
set +e
f=bazel_tools/tools/bash/runfiles/runfiles.bash
source "${{RUNFILES_DIR:-/dev/null}}/$f" 2>/dev/null ||
  source "$(grep -sm1 "^$f " "${{RUNFILES_MANIFEST_FILE:-/dev/null}}" | cut -f2- -d' ')" 2>/dev/null ||
  source "$0.runfiles/$f" 2>/dev/null ||
  source "$(grep -sm1 "^$f " "$0.runfiles_manifest" | cut -f2- -d' ')" 2>/dev/null ||
  source "$(grep -sm1 "^$f " "$0.exe.runfiles_manifest" | cut -f2- -d' ')" 2>/dev/null ||
  {{
    echo >&2 "ERROR: cannot find $f"
    exit 1
  }}
f=
set -e
# --- end runfiles.bash initialization v3 ---

{content}
"""

def _script_with_runfile_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(script, _TEMPLATE.format(content = "\n".join(ctx.attr.content)), is_executable = True)

    runfiles = ctx.runfiles([ctx.file.runfile])
    runfiles = runfiles.merge(ctx.attr._bash_runfiles.default_runfiles)

    return [
        DefaultInfo(
            files = depset([script]),
            default_runfiles = runfiles,
            executable = script,
        ),
    ]

script_with_runfile = rule(
    implementation = _script_with_runfile_impl,
    executable = True,
    attrs = {
        "content": attr.string_list(
            mandatory = True,
        ),
        "runfile": attr.label(
            allow_single_file = True,
            mandatory = True,
        ),
        "_bash_runfiles": attr.label(default = "@bazel_tools//tools/bash/runfiles"),
    },
)
