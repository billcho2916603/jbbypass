// TqHook.mm —— hook TqDna 的 executeCurlRequest（C++ ABI）
// 思路：找到 TqDna 的 image → slide + 0x8830 → mprotect → 写 16 字节跳转
//       trampoline 里放原 4 条指令 + 跳回 +16
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <sys/mman.h>
#include <string>
#include <libkern/OSCacheControl.h>

typedef void (*exec_fn)(const std::string *, const std::string *, bool);
static exec_fn g_orig = nullptr;

static void my_exec(const std::string *url, const std::string *body, bool flag) {
    @autoreleasepool {
        NSLog(@"[TQ] executeCurlRequest url=%s", url ? url->c_str() : "(null)");
        NSLog(@"[TQ] body=%s", body ? body->c_str() : "(null)");
    }
    if (g_orig) g_orig(url, body, flag);
}

static void *make_trampoline(uint8_t *orig, void *cont) {
    void *mem = mmap(NULL, 4096, PROT_READ | PROT_WRITE | PROT_EXEC,
                     MAP_ANON | MAP_PRIVATE, -1, 0);
    if (mem == MAP_FAILED) {
        NSLog(@"[TQ] mmap trampoline failed errno=%d", errno);
        return NULL;
    }
    uint32_t *p = (uint32_t *)mem;
    memcpy(p, orig, 16);                 // 原 4 条指令
    p[4] = 0x58000050;                   // ldr x16, #8
    p[5] = 0xD61F0200;                   // br x16
    *(void **)(p + 6) = cont;            // 跳到 encryptData + 16
    sys_icache_invalidate(mem, 0x40);
    return mem;
}

static void write_patch(void *addr, void *target, uint8_t *out_orig) {
    uintptr_t page = (uintptr_t)addr & ~(uintptr_t)(getpagesize() - 1);
    vm_size_t len = (vm_size_t)getpagesize();

    /* 1) 先只改成可写（不带 X）—— iOS 不允许把带签名的代码页设成 RWX */
    kern_return_t kr = vm_protect(mach_task_self(), (vm_address_t)page, len, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[TQ] vm_protect(RW) failed kr=%d", kr);
        return;
    }
    memcpy(out_orig, addr, 16);
    uint32_t *p = (uint32_t *)addr;
    p[0] = 0x58000050;                   // ldr x16, #8
    p[1] = 0xD61F0200;                   // br x16
    *(void **)(p + 2) = target;
    sys_icache_invalidate(addr, 16);

    /* 2) 写完立刻恢复成 RX —— 不然同一页里其它函数全变成不可执行 */
    kr = vm_protect(mach_task_self(), (vm_address_t)page, len, FALSE,
                    VM_PROT_READ | VM_PROT_EXECUTE);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[TQ] vm_protect(RX restore) failed kr=%d", kr);
    } else {
        NSLog(@"[TQ] page restored to r-x");
    }
}

__attribute__((constructor))
static void tqhook_init(void) {
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || !strstr(name, "TqDna")) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        void *addr = (void *)((uintptr_t)slide + 0x8830);
        NSLog(@"[TQ] found %s slide=%p addr=%p", name, (void *)slide, addr);
        void *tramp = make_trampoline((uint8_t *)addr, (void *)((uintptr_t)addr + 16));
        if (!tramp) return;
        g_orig = (exec_fn)tramp;
        uint8_t orig[16];
        write_patch(addr, (void *)my_exec, orig);
        NSLog(@"[TQ] patched executeCurlRequest -> %p", (void *)my_exec);
        break;
    }
}
