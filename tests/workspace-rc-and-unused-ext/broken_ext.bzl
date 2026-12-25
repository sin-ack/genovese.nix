def _broken_ext_impl(_module_ctx):
    fail("unused dev_dependency extension must not block vendoring")

broken_ext = module_extension(implementation = _broken_ext_impl)
