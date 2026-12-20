"""
This file is passed to bazel cquery --starlark:file to obtain:

- The root of the outputs for the given target
- The files of the target
"""

def _join(*parts):
    return "/".join([p for p in parts if p])

def format(target):
    output = {
        "files": [],
        "executable": None,
    }

    default_info = providers(target)["DefaultInfo"]

    # TODO: Support output groups as well
    for f in default_info.files.to_list():
        output["files"].append({
            "path": f.path,
            "root": f.root.path,
        })
    exe = default_info.files_to_run.executable
    if exe:
        output["executable"] = {
            "path": exe.path,
            "root": exe.root.path,
        }

    return json.encode(output)
