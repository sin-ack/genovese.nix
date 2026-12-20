#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define RESTORE_SIGNALS_VARIABLE "GENOVESE_BAZEL_ENV_RESTORE_SIGNALS"

// See mkBazelEnv.nix for why this is necessary.
static int restore_signals(void) {
  const char *signals = getenv(RESTORE_SIGNALS_VARIABLE);
  if (signals == NULL) {
    return 0;
  }

  while (*signals != '\0') {
    char *end;
    errno = 0;
    long signal_number = strtol(signals, &end, 10);
    if (end == signals || errno != 0 || signal_number <= 0 ||
        signal_number >= NSIG) {
      fprintf(stderr, "Invalid %s: %s\n", RESTORE_SIGNALS_VARIABLE,
              getenv(RESTORE_SIGNALS_VARIABLE));
      return 1;
    }
    if (signal((int)signal_number, SIG_DFL) == SIG_ERR) {
      fprintf(stderr, "Failed to restore signal %ld: %s\n", signal_number,
              strerror(errno));
      return 1;
    }

    signals = end;
    while (*signals == ' ') {
      signals++;
    }
  }

  // Don't leak into nested namespaces.
  return unsetenv(RESTORE_SIGNALS_VARIABLE) == 0 ? 0 : 1;
}

static int run_ldconfig(const char *ldconfig) {
  const char *ldconfig_argv[] = {
      ldconfig, "-f", "/etc/ld.so.conf", "-C", "/etc/ld.so.cache", "-X", NULL,
  };
  char *const clean_environment[] = {NULL};
  pid_t pid;

  int error = posix_spawn(&pid, ldconfig, NULL, NULL,
                          (char *const *)ldconfig_argv, clean_environment);
  if (error != 0) {
    fprintf(stderr, "Failed to run ldconfig: %s\n", strerror(error));
    return 1;
  }

  int status;
  if (waitpid(pid, &status, 0) == -1) {
    fprintf(stderr, "Failed to wait for ldconfig: %s\n", strerror(errno));
    return 1;
  }

  if (WIFEXITED(status)) {
    if (WEXITSTATUS(status) != 0) {
      fprintf(stderr, "ldconfig exited %d\n", WEXITSTATUS(status));
      return 1;
    }
  } else if (WIFSIGNALED(status)) {
    fprintf(stderr, "ldconfig killed by signal %d\n", WTERMSIG(status));
    return 1;
  } else {
    fputs("ldconfig did not exit normally\n", stderr);
    return 1;
  }

  return 0;
}

int main(int argc, char *argv[]) {
  if (argc >= 3 && strcmp(argv[1], "--host-glibc") == 0) {
    // We're on a regular Linux distro (not NixOS), which doesn't need the
    // ld.so.cache regeneration.
    if (restore_signals() != 0) {
      return 1;
    }
    execvp(argv[2], &argv[2]);
    fprintf(stderr, "Failed to exec %s: %s\n", argv[2], strerror(errno));
    return 1;
  }

  if (argc < 4 || strcmp(argv[1], "--host-glibc") == 0) {
    fputs("Usage: container-init LDCONFIG LIBDIR COMMAND [ARG...]\n"
          "       container-init --host-glibc COMMAND [ARG...]\n", stderr);
    return 2;
  }

  // The overlay retains the host's files and their permissions. Remove any
  // existing cache and configuration so that the unprivileged user can create
  // private replacements in the writable upper layer.
  if ((unlink("/etc/ld.so.conf") != 0 && errno != ENOENT) ||
      (unlink("/etc/ld.so.cache") != 0 && errno != ENOENT)) {
    fprintf(stderr, "Failed to prepare the dynamic linker configuration: %s\n",
            strerror(errno));
    return 1;
  }

  FILE *ld_so_conf = fopen("/etc/ld.so.conf", "w");
  if (ld_so_conf == NULL) {
    fprintf(stderr, "Failed to open /etc/ld.so.conf: %s\n", strerror(errno));
    return 1;
  }
  if (fprintf(ld_so_conf, "%s\n", argv[2]) < 0 || fclose(ld_so_conf) != 0) {
    fprintf(stderr, "Failed to write /etc/ld.so.conf: %s\n", strerror(errno));
    return 1;
  }

  if (run_ldconfig(argv[1]) != 0 || restore_signals() != 0) {
    return 1;
  }

  execv(argv[3], &argv[3]);
  fprintf(stderr, "Failed to exec %s: %s\n", argv[3], strerror(errno));
  return 1;
}
