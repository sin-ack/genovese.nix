#define _GNU_SOURCE

#include <dlfcn.h>
#include <errno.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#define INSTALL_BASE_ENV "GENOVESE_INSTALL_BASE"

// 2099-12-31 23:59:59 UTC
#define FUTURE_MTIME ((time_t)4102444799LL)

#ifdef __APPLE__
#define PRELOAD_ENV "DYLD_INSERT_LIBRARIES"
#else
#define PRELOAD_ENV "LD_PRELOAD"
#endif

static char *install_base = NULL;
static size_t install_base_len = 0;

static const char *get_program_basename(void) {
#ifdef __APPLE__
  return getprogname();
#else
  return program_invocation_short_name;
#endif
}

static bool is_under_install_base(const char *path) {
  if (install_base == NULL || path == NULL) {
    return false;
  }
  return strncmp(path, install_base, install_base_len) == 0 &&
         path[install_base_len] == '/';
}

static void strip_self_from_preload(void) {
  const char *preload = getenv(PRELOAD_ENV);
  if (preload == NULL || *preload == '\0') {
    return;
  }

  Dl_info info;
  if (dladdr((const void *)&strip_self_from_preload, &info) == 0 ||
      info.dli_fname == NULL || info.dli_fname[0] == '\0') {
    unsetenv(PRELOAD_ENV);
    return;
  }

  const char *self_path = info.dli_fname;
  size_t self_len = strlen(self_path);
  size_t preload_len = strlen(preload);

  char *filtered = malloc(preload_len + 1);
  if (filtered == NULL) {
    unsetenv(PRELOAD_ENV);
    return;
  }

  size_t out_len = 0;
  const char *p = preload;
  while (*p != '\0') {
#ifdef __APPLE__
    while (*p == ':') {
      p++;
    }
#else
    while (*p == ':' || *p == ' ') {
      p++;
    }
#endif
    if (*p == '\0') {
      break;
    }

    const char *start = p;
#ifdef __APPLE__
    while (*p != '\0' && *p != ':') {
      p++;
    }
#else
    while (*p != '\0' && *p != ':' && *p != ' ') {
      p++;
    }
#endif
    size_t tok_len = (size_t)(p - start);

    if (tok_len == self_len && memcmp(start, self_path, self_len) == 0) {
      continue;
    }

    if (out_len > 0) {
      filtered[out_len++] = ':';
    }
    memcpy(filtered + out_len, start, tok_len);
    out_len += tok_len;
  }

  if (out_len == 0) {
    unsetenv(PRELOAD_ENV);
  } else {
    filtered[out_len] = '\0';
    setenv(PRELOAD_ENV, filtered, 1);
  }

  free(filtered);
}

__attribute__((constructor)) static void install_base_shim_init(void) {
  const char *prog = get_program_basename();
  if (prog == NULL || strcmp(prog, "bazel") != 0) {
    return;
  }

  const char *env_base = getenv(INSTALL_BASE_ENV);
  if (env_base != NULL && env_base[0] != '\0') {
    size_t len = strlen(env_base);
    while (len > 1 && env_base[len - 1] == '/') {
      len--;
    }
    if (!(len == 1 && env_base[0] == '/')) {
      install_base = malloc(len + 1);
      if (install_base != NULL) {
        memcpy(install_base, env_base, len);
        install_base[len] = '\0';
        install_base_len = len;
      }
    }
  }

  strip_self_from_preload();
  unsetenv(INSTALL_BASE_ENV);
}

#ifdef __APPLE__

#define DYLD_INTERPOSE(_replacement, _replacee)                                \
  __attribute__((used)) static struct {                                        \
    const void *replacement;                                                   \
    const void *replacee;                                                      \
  } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = {  \
      (const void *)(unsigned long)&_replacement,                              \
      (const void *)(unsigned long)&_replacee,                                 \
  };

static int genovese_stat(const char *path, struct stat *buf) {
  int ret = stat(path, buf);
  if (ret == 0 && S_ISREG(buf->st_mode) && is_under_install_base(path)) {
    buf->st_mtimespec.tv_sec = FUTURE_MTIME;
    buf->st_mtimespec.tv_nsec = 0;
  }
  return ret;
}

DYLD_INTERPOSE(genovese_stat, stat)

#else

int stat(const char *path, struct stat *buf) {
  typedef int (*stat_fn)(const char *, struct stat *);
  static stat_fn real_stat = NULL;
  stat_fn fn = __atomic_load_n(&real_stat, __ATOMIC_ACQUIRE);
  if (fn == NULL) {
    fn = (stat_fn)dlsym(RTLD_NEXT, "stat");
    if (fn == NULL) {
      errno = ENOSYS;
      return -1;
    }
    __atomic_store_n(&real_stat, fn, __ATOMIC_RELEASE);
  }

  int ret = fn(path, buf);
  if (ret == 0 && S_ISREG(buf->st_mode) && is_under_install_base(path)) {
    buf->st_mtim.tv_sec = FUTURE_MTIME;
    buf->st_mtim.tv_nsec = 0;
  }
  return ret;
}

int stat64(const char *path, struct stat64 *buf) {
  typedef int (*stat64_fn)(const char *, struct stat64 *);
  static stat64_fn real_stat64 = NULL;
  stat64_fn fn = __atomic_load_n(&real_stat64, __ATOMIC_ACQUIRE);
  if (fn == NULL) {
    fn = (stat64_fn)dlsym(RTLD_NEXT, "stat64");
    if (fn == NULL) {
      errno = ENOSYS;
      return -1;
    }
    __atomic_store_n(&real_stat64, fn, __ATOMIC_RELEASE);
  }

  int ret = fn(path, buf);
  if (ret == 0 && S_ISREG(buf->st_mode) && is_under_install_base(path)) {
    buf->st_mtim.tv_sec = FUTURE_MTIME;
    buf->st_mtim.tv_nsec = 0;
  }
  return ret;
}

int __xstat(int ver, const char *path, struct stat *buf) {
  typedef int (*xstat_fn)(int, const char *, struct stat *);
  static xstat_fn real_xstat = NULL;
  xstat_fn fn = __atomic_load_n(&real_xstat, __ATOMIC_ACQUIRE);
  if (fn == NULL) {
    fn = (xstat_fn)dlsym(RTLD_NEXT, "__xstat");
    if (fn == NULL) {
      errno = ENOSYS;
      return -1;
    }
    __atomic_store_n(&real_xstat, fn, __ATOMIC_RELEASE);
  }

  int ret = fn(ver, path, buf);
  if (ret == 0 && S_ISREG(buf->st_mode) && is_under_install_base(path)) {
    buf->st_mtim.tv_sec = FUTURE_MTIME;
    buf->st_mtim.tv_nsec = 0;
  }
  return ret;
}

int __xstat64(int ver, const char *path, struct stat64 *buf) {
  typedef int (*xstat64_fn)(int, const char *, struct stat64 *);
  static xstat64_fn real_xstat64 = NULL;
  xstat64_fn fn = __atomic_load_n(&real_xstat64, __ATOMIC_ACQUIRE);
  if (fn == NULL) {
    fn = (xstat64_fn)dlsym(RTLD_NEXT, "__xstat64");
    if (fn == NULL) {
      errno = ENOSYS;
      return -1;
    }
    __atomic_store_n(&real_xstat64, fn, __ATOMIC_RELEASE);
  }

  int ret = fn(ver, path, buf);
  if (ret == 0 && S_ISREG(buf->st_mode) && is_under_install_base(path)) {
    buf->st_mtim.tv_sec = FUTURE_MTIME;
    buf->st_mtim.tv_nsec = 0;
  }
  return ret;
}

#endif
