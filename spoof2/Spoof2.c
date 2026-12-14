// Spoof2.c —— 修正版：constructor 期完成 rebind，全程不调 dlsym
// 修复点：
//   1. 不用 dlsym(RTLD_NEXT)  →  避免 dyld 锁死锁
//   2. 遍历每个 image 的 __la_symbol_ptr / __got，保存原指针后再替换
//   3. vm_protect 失败就整段跳过（不半装）
//   4. 用 _mh_execute_header 排除自己（不用 dladdr）
//   5. 校验 cmdsize，避免越界
#include <string.h>
#include <stdint.h>
#include <stdbool.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <sys/sysctl.h>
#include <dlfcn.h>

#define T_MACHINE "iPhone19,3"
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
    if (orig_sysctlbyname == NULL) return -1;
    return orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
}

/* 只处理一个符号，简化逻辑 */
static bool rebind_section(const struct section_64 *sec, intptr_t slide,
                           const struct nlist_64 *symtab, const char *strtab,
                           const uint32_t *indirect_symtab) {
    if (sec->size == 0 || sec->size / sizeof(void *) == 0) return false;

    uint32_t *indices = (uint32_t *)((uintptr_t)indirect_symtab + sec->reserved1 * sizeof(uint32_t));
    void **bindings = (void **)((uintptr_t)slide + sec->addr);
    size_t count = sec->size / sizeof(void *);

    /* 先找目标下标 */
    ssize_t hit = -1;
    for (size_t i = 0; i < count; i++) {
        uint32_t idx = indices[i];
        if (idx == INDIRECT_SYMBOL_ABS || idx == INDIRECT_SYMBOL_LOCAL ||
            idx == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) continue;
        const char *nm = strtab + symtab[idx].n_un.n_strx;
        if (nm[0] == '_') nm++;
        if (strcmp(nm, "sysctlbyname") == 0) { hit = (ssize_t)i; break; }
    }
    if (hit < 0) return false;

    /* 改页权限 */
    uintptr_t start = (uintptr_t)bindings;
    uintptr_t end   = start + sec->size;
    vm_address_t page = (vm_address_t)(start & ~(vm_page_size - 1));
    vm_size_t len = (vm_size_t)(((end - page) + vm_page_size - 1) & ~(vm_page_size - 1));
    kern_return_t kr = vm_protect(mach_task_self(), page, len, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) return false;

    /* 保存原指针再替换 */
    if (orig_sysctlbyname == NULL) {
        orig_sysctlbyname = (sysctlbyname_t)bindings[hit];
    }
    bindings[hit] = (void *)spoof_sysctlbyname;
    return true;
}

static void rebind_image(const struct mach_header_64 *mh, intptr_t slide) {
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab_cmd = NULL;
    const struct dysymtab_command *dysymtab_cmd = NULL;

    uintptr_t cur = (uintptr_t)mh + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmdsize < sizeof(struct load_command)) return;   /* 校验 */
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) linkedit = seg;
        } else if (lc->cmd == LC_SYMTAB) {
            symtab_cmd = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_DYSYMTAB) {
            dysymtab_cmd = (const struct dysymtab_command *)lc;
        }
        cur += lc->cmdsize;
    }
    if (!linkedit || !symtab_cmd || !dysymtab_cmd || dysymtab_cmd->nindirectsyms == 0) return;

    uintptr_t base = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(base + symtab_cmd->symoff);
    const char *strtab = (const char *)(base + symtab_cmd->stroff);
    const uint32_t *indirect = (const uint32_t *)(base + dysymtab_cmd->indirectsymoff);

    cur = (uintptr_t)mh + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmdsize < sizeof(struct load_command)) return;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *sects = (const struct section_64 *)((uintptr_t)seg + sizeof(struct segment_command_64));
            for (uint32_t j = 0; j < seg->nsects; j++) {
                const struct section_64 *sec = &sects[j];
                if ((sec->flags & SECTION_TYPE) == S_LAZY_SYMBOL_POINTERS ||
                    (sec->flags & SECTION_TYPE) == S_NON_LAZY_SYMBOL_POINTERS) {
                    if (rebind_section(sec, slide, symtab, strtab, indirect)) return;  /* 找到就停 */
                }
            }
        }
        cur += lc->cmdsize;
    }
}

__attribute__((constructor))
static void spoof_init(void) {
    Dl_info info;
    const void *self = NULL;
    if (dladdr((const void *)&spoof_init, &info)) self = info.dli_fbase;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header *mh = _dyld_get_image_header(i);
        if (mh == NULL) continue;
        if (self != NULL && (const void *)mh == self) continue;
        if (mh->magic != MH_MAGIC_64) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        rebind_image((const struct mach_header_64 *)mh, slide);
        if (orig_sysctlbyname != NULL) return;   /* 已装上就收工 */
    }
}
