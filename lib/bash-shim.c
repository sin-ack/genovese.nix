#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// Nixpkgs bash sets PATH=/no-such-path hardcoded inside the binary by default,
// which breaks Bazel rules that use
// `ctx.actions.run_shell(..., use_default_shell_env = False)` (the default)
// because `use_default_shell_env=False` disables passing the `PATH` variable to
// bash and relies on the standard fallback PATH instead to locate basic
// POSIX utilities.
// FIXME: This is arguably a bug in Bazel and upstream should pass PATH even
//        with `use_default_shell_env=False`.
int main(int argc, char *argv[]) {
  (void)argc;
  if (getenv("PATH") == NULL) {
    setenv("PATH", "/usr/local/bin:/usr/bin:/bin", 1);
  }
  execv(REAL_BASH, argv);
  perror("execv(" REAL_BASH ")");
  return 127;
}
