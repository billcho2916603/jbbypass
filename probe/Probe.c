// Probe.c —— 空壳探针
// 目的：只验证 App 是否检测「额外的 dylib / Mach-O 被改」
// 不做任何 hook，不碰任何系统调用，只在加载时写一行 stderr
#include <stdio.h>
#include <unistd.h>

__attribute__((constructor))
static void probe_init(void) {
    fprintf(stderr, "[PROBE] empty dylib loaded, pid=%d\n", (int)getpid());
}
