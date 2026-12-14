#include <dlfcn.h>
#include <errno.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/utsname.h>

#define SPOOF_MACHINE "iPhone15,3"

typedef int (*uname_t)(struct utsname *);
typedef int (*sysctlbyname_t)(const char *, void *, size_t *, void *, size_t);
typedef int (*sysctl_t)(int *, u_int, void *, size_t *, void *, size_t);

static uname_t orig_uname = NULL;
static sysctlbyname_t orig_sysctlbyname = NULL;
static sysctl_t orig_sysctl = NULL;
static const void *self_image_base = NULL;

static int fill_spoof_string(void *oldp, size_t *oldlenp, const char *val) {
    size_t len = strlen(val) + 1;
    if (oldlenp == NULL) {
        errno = EINVAL;
        return -1;
    }
    if (oldp == NULL) {
        *oldlenp = len;
        return 0;
    }
    if (*oldlenp < len) {
        *oldlenp = len;
        errno = ENOMEM;
        return -1;
    }
    memcpy(oldp, val, len);
    *oldlenp = len;
    return 0;
}

static int hook_uname(struct utsname *u) {
    int ret = orig_uname(u);
    if (ret == 0 && u != NULL) {
        strlcpy(u->machine, SPOOF_MACHINE, sizeof(u->machine));
    }
    return ret;
}

static int hook_sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (name != NULL && strcmp(name, "hw.machine") == 0) {
        return fill_spoof_string(oldp, oldlenp, SPOOF_MACHINE);
    }
    return orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
}

static int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (name != NULL && namelen == 2 && name[0] == CTL_HW && name[1] == HW_MACHINE) {
        return fill_spoof_string(oldp, oldlenp, SPOOF_MACHINE);
    }
    return orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
}

struct rebinding {
    const char *name;
    void *replacement;
};

static struct rebinding g_rebindings[] = {
    { "uname",        (void *)hook_uname },
    { "sysctlbyname", (void *)hook_sysctlbyname },
    { "sysctl",       (void *)hook_sysctl },
};
static const size_t g_rebindings_count = sizeof(g_rebindings) / sizeof(g_rebindings[0]);

static void rebind_section(const struct section_64 *section,
                           intptr_t slide,
                           const struct nlist_64 *symtab,
                           const char *strtab,
                           const uint32_t *indirect_symtab) {
    uint32_t *indirect_symbol_indices = (uint32_t *)(indirect_symtab + section->reserved1);
    void **indirect_symbol_bindings = (void **)((uintptr_t)slide + section->addr);
    size_t count = section->size / sizeof(void *);
    bool made_writable = false;

    for (size_t i = 0; i < count; i++) {
        uint32_t symtab_index = indirect_symbol_indices[i];
        if (symtab_index == INDIRECT_SYMBOL_ABS ||
            symtab_index == INDIRECT_SYMBOL_LOCAL ||
            symtab_index == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) {
            continue;
        }
        uint32_t strtab_offset = symtab[symtab_index].n_un.n_strx;
        const char *symbol_name = strtab + strtab_offset;
        if (symbol_name[0] == '_') {
            symbol_name++;
        }

        for (size_t j = 0; j < g_rebindings_count; j++) {
            if (strcmp(symbol_name, g_rebindings[j].name) == 0) {
                if (!made_writable) {
                    uintptr_t start = (uintptr_t)indirect_symbol_bindings;
                    uintptr_t end = start + (uintptr_t)section->size;
                    vm_address_t page_start = (vm_address_t)(start & ~(vm_page_size - 1));
                    vm_size_t page_len = (vm_size_t)(((end - page_start) + vm_page_size - 1) & ~(vm_page_size - 1));
                    kern_return_t kr = vm_protect(
                        mach_task_self(),
                        page_start,
                        page_len,
                        0,
                        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY
                    );
                    if (kr != KERN_SUCCESS) {
                        return;
                    }
                    made_writable = true;
                }
                indirect_symbol_bindings[i] = g_rebindings[j].replacement;
                break;
            }
        }
    }
}

static void rebind_image_callback(const struct mach_header *mh, intptr_t slide) {
    if (mh == NULL || (const void *)mh == self_image_base || mh->magic != MH_MAGIC_64) {
        return;
    }

    Dl_info img_info;
    if (!dladdr((const void *)mh, &img_info) || img_info.dli_fname == NULL) {
        return;
    }
    if (strstr(img_info.dli_fname, ".app/") == NULL) {
        return;
    }

    const struct mach_header_64 *header = (const struct mach_header_64 *)mh;
    const struct segment_command_64 *linkedit_seg = NULL;
    const struct symtab_command *symtab_cmd = NULL;
    const struct dysymtab_command *dysymtab_cmd = NULL;

    uintptr_t cur = (uintptr_t)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) {
                linkedit_seg = seg;
            }
        } else if (lc->cmd == LC_SYMTAB) {
            symtab_cmd = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_DYSYMTAB) {
            dysymtab_cmd = (const struct dysymtab_command *)lc;
        }
        cur += lc->cmdsize;
    }

    if (!linkedit_seg || !symtab_cmd || !dysymtab_cmd || !dysymtab_cmd->nindirectsyms) {
        return;
    }

    uintptr_t linkedit_base = (uintptr_t)slide + linkedit_seg->vmaddr - linkedit_seg->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(linkedit_base + symtab_cmd->symoff);
    const char *strtab = (const char *)(linkedit_base + symtab_cmd->stroff);
    const uint32_t *indirect_symtab = (const uint32_t *)(linkedit_base + dysymtab_cmd->indirectsymoff);

    cur = (uintptr_t)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_DATA) == 0 || strcmp(seg->segname, "__DATA_CONST") == 0) {
                const struct section_64 *sects = (const struct section_64 *)(cur + sizeof(struct segment_command_64));
                for (uint32_t j = 0; j < seg->nsects; j++) {
                    uint32_t type = sects[j].flags & SECTION_TYPE;
                    if (type == S_LAZY_SYMBOL_POINTERS || type == S_NON_LAZY_SYMBOL_POINTERS) {
                        rebind_section(&sects[j], slide, symtab, strtab, indirect_symtab);
                    }
                }
            }
        }
        cur += lc->cmdsize;
    }
}

__attribute__((constructor))
static void device_spoof_init(void) {
    Dl_info dli;
    if (dladdr((const void *)device_spoof_init, &dli)) {
        self_image_base = dli.dli_fbase;
    }
    orig_uname = (uname_t)dlsym(RTLD_DEFAULT, "uname");
    orig_sysctlbyname = (sysctlbyname_t)dlsym(RTLD_DEFAULT, "sysctlbyname");
    orig_sysctl = (sysctl_t)dlsym(RTLD_DEFAULT, "sysctl");

    if (orig_uname && orig_sysctlbyname && orig_sysctl) {
        _dyld_register_func_for_add_image(rebind_image_callback);
    }
}
