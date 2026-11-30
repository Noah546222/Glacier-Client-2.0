#pragma once
// Everything build-dependent lives here. Nothing in this file is a real game value:
// every address is Unset until you fill it from your own dump of the 26.62 binary.
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace cfg {

enum class AddrKind { Unset, FileOffset, Rva, RuntimeVa };

struct Value {
    AddrKind kind = AddrKind::Unset;
    uint64_t value = 0;
    const char* source = "unset";  // e.g. "IDA, minecraftpe 26.62, xref to string X"
    bool isSet() const { return kind != AddrKind::Unset; }
};

// Game concepts a module can depend on. Each maps to one Value below.
enum class Need : uint32_t {
    LocalPlayer  = 1u << 0,
    ActorList    = 1u << 1,
    AttackCall   = 1u << 2,
    ActorMotion  = 1u << 3,
    ContainerOps = 1u << 4,
    RenderHook   = 1u << 5,
    ViewMatrix   = 1u << 6,
    PacketSend   = 1u << 7,
    ChatSend     = 1u << 8,
};
constexpr uint32_t operator|(Need a, Need b) { return uint32_t(a) | uint32_t(b); }
constexpr uint32_t operator|(uint32_t a, Need b) { return a | uint32_t(b); }

struct BuildConfig {
    // Told to me by you:
    const char* gameVersion = "26.62";
    // ASSUMPTION (not from your artifacts): the main binary's path contains this string.
    const char* moduleName = "minecraftpe";
    // UNKNOWN: fill from your binary. While unset, module identity is reported as unverified.
    std::optional<uint64_t> expectedImageSize;

    Value localPlayer, actorList, attackCall, actorMotion, containerOps,
          renderHook, viewMatrix, packetSend, chatSend;

    const Value& get(Need n) const {
        switch (n) {
            case Need::LocalPlayer:  return localPlayer;
            case Need::ActorList:    return actorList;
            case Need::AttackCall:   return attackCall;
            case Need::ActorMotion:  return actorMotion;
            case Need::ContainerOps: return containerOps;
            case Need::RenderHook:   return renderHook;
            case Need::ViewMatrix:   return viewMatrix;
            case Need::PacketSend:   return packetSend;
            case Need::ChatSend:     return chatSend;
        }
        return localPlayer;
    }
};

inline const char* NeedName(Need n) {
    switch (n) {
        case Need::LocalPlayer:  return "LocalPlayer";
        case Need::ActorList:    return "ActorList";
        case Need::AttackCall:   return "AttackCall";
        case Need::ActorMotion:  return "ActorMotion";
        case Need::ContainerOps: return "ContainerOps";
        case Need::RenderHook:   return "RenderHook";
        case Need::ViewMatrix:   return "ViewMatrix";
        case Need::PacketSend:   return "PacketSend";
        case Need::ChatSend:     return "ChatSend";
    }
    return "?";
}

inline BuildConfig& Config() {
    static BuildConfig c;  // <- fill the Values here, each with its source string
    return c;
}

// Names of unset needs inside a mask, comma-separated. Empty string means ready.
inline std::string MissingNeeds(uint32_t mask) {
    static const Need all[] = {Need::LocalPlayer, Need::ActorList, Need::AttackCall,
        Need::ActorMotion, Need::ContainerOps, Need::RenderHook, Need::ViewMatrix,
        Need::PacketSend, Need::ChatSend};
    std::string out;
    for (Need n : all) {
        if ((mask & uint32_t(n)) && !Config().get(n).isSet()) {
            if (!out.empty()) out += ", ";
            out += NeedName(n);
        }
    }
    return out;
}

// Finds the main game image and reports its size. A partial or missing image is a failure.
inline std::string ImageStatus() {
    const BuildConfig& c = Config();
    for (uint32_t i = 0, n = _dyld_image_count(); i < n; ++i) {
        const char* name = _dyld_get_image_name(i);
        if (!name || !strstr(name, c.moduleName)) continue;
        auto* mh = reinterpret_cast<const mach_header_64*>(_dyld_get_image_header(i));
        if (!mh || mh->magic != MH_MAGIC_64) continue;
        uint64_t lo = UINT64_MAX, hi = 0;
        auto* lc = reinterpret_cast<const load_command*>(mh + 1);
        for (uint32_t k = 0; k < mh->ncmds; ++k) {
            if (lc->cmdsize < sizeof(load_command)) return "image: malformed load commands";
            if (lc->cmd == LC_SEGMENT_64) {
                auto* s = reinterpret_cast<const segment_command_64*>(lc);
                if (std::strcmp(s->segname, "__PAGEZERO") != 0) {
                    lo = std::min<uint64_t>(lo, s->vmaddr);
                    hi = std::max<uint64_t>(hi, s->vmaddr + s->vmsize);
                }
            }
            lc = reinterpret_cast<const load_command*>(reinterpret_cast<const char*>(lc) + lc->cmdsize);
        }
        if (hi <= lo) return "image: no segments found";
        uint64_t size = hi - lo;
        char buf[160];
        if (!c.expectedImageSize) {
            std::snprintf(buf, sizeof buf, "image found, size 0x%llx, expected size unset: identity UNVERIFIED",
                          (unsigned long long)size);
        } else if (*c.expectedImageSize != size) {
            std::snprintf(buf, sizeof buf, "image size 0x%llx != expected 0x%llx: WRONG BUILD, features locked",
                          (unsigned long long)size, (unsigned long long)*c.expectedImageSize);
        } else {
            std::snprintf(buf, sizeof buf, "image size 0x%llx matches expected", (unsigned long long)size);
        }
        return buf;
    }
    return "image: game module not found, features locked";
}

}  // namespace cfg

// ---------------------------------------------------------------- module registry
enum class Category { Combat, Movement, Player, Render, Misc };

// UI-side setting. Defaults here are menu defaults only, NOT game values, and are uncalibrated.
struct Setting {
    enum class Kind { Slider, Mode };
    const char* name;
    Kind kind;
    float min = 0, max = 1;
    std::atomic<float> value{0};
    std::atomic<int> index{0};
    std::vector<const char*> options;
};
inline Setting* MakeSlider(const char* name, float lo, float hi, float def) {
    auto* s = new Setting{name, Setting::Kind::Slider};
    s->min = lo; s->max = hi; s->value = def;
    return s;
}
inline Setting* MakeMode(const char* name, std::vector<const char*> opts, int def) {
    auto* s = new Setting{name, Setting::Kind::Mode};
    s->options = std::move(opts); s->index = def;
    return s;
}

struct Module {
    const char* name;
    Category category;
    uint32_t needs;
    std::atomic<bool> enabled{false};
    std::vector<Setting*> settings;
    Module(const char* n, Category c, uint32_t m) : name(n), category(c), needs(m) {}
};

inline std::vector<Module*>& Modules() {
    using cfg::Need;
    static std::vector<Module*> m = [] {
        const uint32_t kCombat = Need::LocalPlayer | Need::ActorList | Need::AttackCall;
        const uint32_t kMove   = Need::LocalPlayer | Need::ActorMotion;
        const uint32_t kPlayer = Need::LocalPlayer | Need::ContainerOps;
        const uint32_t kRender = uint32_t(Need::RenderHook);
        const uint32_t kEsp    = Need::RenderHook | Need::ViewMatrix | Need::ActorList;
        const uint32_t kMisc   = Need::LocalPlayer | Need::PacketSend;
        const uint32_t kChat   = uint32_t(Need::ChatSend);
        std::vector<Module*> v;
        auto add = [&](const char* n, Category c, uint32_t needs) { v.push_back(new Module(n, c, needs)); };
        using C = Category;
        for (auto n : {"AutoBow","AutoExplosion","AutoGapple","AutoHeal","AutoPotion","AutoSwap","AutoTotem","AutoWeapon","FakeRotations","HitBoxes","KillAura"}) add(n, C::Combat, kCombat);
        for (auto n : {"AutoJump","AutoSprint","EdgeJump","Eagle","ElytraBooster","ElytraTarget","Flight","Follow","GuiMove","InventoryMove"}) add(n, C::Movement, kMove);
        for (auto n : {"AutoEat","AutoJoin","AutoLeave","AutoRepair","AutoRespawn","AutoTool","ClickPearl","EffectsRemover","FastBreak","PacketMine"}) add(n, C::Player, kPlayer);
        for (auto n : {"Animations","ArmorDurability","Arrows","AspectRatio","ChinaHat","Crosshair","CustomFOV","CustomHand","CustomWorld"}) add(n, C::Render, kRender);
        for (auto n : {"BlockESP","EntityESP"}) add(n, C::Render, kEsp);
        for (auto n : {"AuctionAssist","AutoAccept","AutoClear","AutoFish","AutoSetup","ChestStealer","CleanerEXP","Disabler","EnchantEXP"}) add(n, C::Misc, kMisc);
        for (auto n : {"ChatMacros","FancyChat"}) add(n, C::Misc, kChat);
        auto find = [&](const char* n) -> Module* {
            for (Module* x : v) if (std::strcmp(x->name, n) == 0) return x;
            return nullptr;
        };
        if (Module* e = find("Eagle")) {
            e->settings.push_back(MakeSlider("Safe Distance", 0.f, 5.f, 2.8f));
            e->settings.push_back(MakeMode("Mode", {"Always", "On Edge"}, 1));
        }
        if (Module* k = find("KillAura")) k->settings.push_back(MakeSlider("Range", 1.f, 6.f, 3.f));
        if (Module* h = find("HitBoxes")) h->settings.push_back(MakeSlider("Expand", 0.f, 1.f, 0.2f));
        if (Module* f = find("Flight")) f->settings.push_back(MakeSlider("Speed", 0.1f, 5.f, 1.f));
        return v;
    }();
    return m;
}
