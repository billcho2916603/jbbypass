// Spoof.c —— 干净实现：__interpose + dlsym(RTLD_NEXT)
// 目标：返回值与真机完全一致（iPhone15,3 / D74AP / t8120）
// 用途：对照实验 —— 若仍崩，说明问题在 hook 机制而非值
#include <string.h>
#include <dlfcn.h>
#include <sys/sysctl.h>

#define T_MACHINE "iPhone15,3"
#define T_MODEL   "D74AP"
#define T_TARGET  "t8120"

typedef int (*sysctlbyname_t)(const char *, void *, size_t *, void *, size_t);
static sysctlbyname_t orig_sysctlbyname = NULL;

static int spoof_fill(void *oldp, size_t *oldlenp, const char *val) {
    size_t len = strlen(val) + 1;
    if (oldlenp == NULL) return -1;
    if (oldp == NULL) { *oldlenp = len; return 0; }
    if (*oldlenp < len) { *oldlenp = len; return -1; }
    memcpy(oldp, val, len);
    *oldlenp = len;
    return 0;
}

static int spoof_sysctlbyname(const char *name, void *oldp, size_t *oldlenp,
                              void *newp, size_t newlen) {
    if (name != NULL) {
        if (strcmp(name, "hw.machine") == 0) return spoof_fill(oldp, oldlenp, T_MACHINE);
        if (strcmp(name, "hw.model")   == 0) return spoof_fill(oldp, oldlenp, T_MODEL);
        if (strcmp(name, "hw.target")  == 0) return spoof_fill(oldp, oldlenp, T_TARGET);
    }
    if (orig_sysctlbyname == NULL) {
        orig_sysctlbyname = (sysctlbyname_t)dlsym(RTLD_NEXT, "sysctlbyname");
    }
    if (orig_sysctlbyname == NULL) return -1;
    return orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
}

__attribute__((used)) static struct {
    const void *replacement;
    const void *replacee;
} _interposers[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)spoof_sysctlbyname, (const void *)sysctlbyname },
};
