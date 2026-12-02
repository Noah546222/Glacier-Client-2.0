// Implements the parts of GameCore.h that need the live process: image identity, and the
// GameInterface seam that Modules.mm calls through. Nothing here invents a game value.
#include "GameCore.h"
#include "GameInterface.h"

#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <cstring>

namespace core {

ModuleStatus checkMinecraftImage() {
    ModuleStatus status;
    for (uint32_t i = 0, n = _dyld_image_count(); i < n; ++i) {
        const char* name = _dyld_get_image_name(i);
        if (!name || !strstr(name, "minecraftpe")) continue;
        auto* mh = reinterpret_cast<const mach_header_64*>(_dyld_get_image_header(i));
        if (!mh || mh->magic != MH_MAGIC_64) continue;
        status.found = true;
        uint64_t lo = UINT64_MAX, hi = 0;
        auto* lc = reinterpret_cast<const load_command*>(mh + 1);
        for (uint32_t k = 0; k < mh->ncmds; ++k) {
            if (lc->cmdsize < sizeof(load_command)) break;
            if (lc->cmd == LC_SEGMENT_64) {
                auto* s = reinterpret_cast<const segment_command_64*>(lc);
                if (strcmp(s->segname, "__PAGEZERO") != 0) {
                    lo = std::min<uint64_t>(lo, s->vmaddr);
                    hi = std::max<uint64_t>(hi, s->vmaddr + s->vmsize);
                }
            }
            lc = reinterpret_cast<const load_command*>(reinterpret_cast<const char*>(lc) + lc->cmdsize);
        }
        if (hi > lo) status.size = hi - lo;
        break;
    }
    return status;
}

GameInterface& GameInterface::instance() {
    static GameInterface i;
    return i;
}

}  // namespace core
