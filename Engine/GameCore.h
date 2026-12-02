#pragma once
// The ONLY place build-dependent facts about Minecraft 26.62 may live. Every value here starts
// Unset. Nothing in Modules.mm is allowed to hardcode an offset, a signature, or a struct layout;
// it must go through Need/Resolver so a wrong or missing value fails loud instead of acting on
// garbage. See SIGNATURE_RECIPES.md for how to find the real value for each Need on this build.
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

#include "GameMath.h"

namespace core {

enum class AddrKind { Unset, FileOffset, Rva, RuntimeVa };

struct Resolved {
    AddrKind kind = AddrKind::Unset;
    uint64_t value = 0;
    std::string source;  // e.g. "IDA, minecraftpe 26.62, xref to 'PlayerAuthInputPacket'"
    bool isSet() const { return kind != AddrKind::Unset; }
};

// Every distinct fact a module might need. One module can need several.
enum class Need {
    LocalPlayerPtr,     // pointer (or a recipe to get one) to the local player's entity
    EntityList,         // the live list/array of spawned entities (for targeting + ESP)
    EntityIsAlive,      // how to test an entity pointer is still valid this frame
    AttackFunction,      // the function that performs a melee attack on a target entity
    EntityPositionRW,    // read AND write an entity's position (Fly, Scaffold tower, Phase, AntiVoid)
    EntityVelocityW,     // write an entity's velocity (Velocity module's own motion, strafing)
    EntityRotationRW,    // read/write look yaw+pitch (Aim Assist, KillAura silent aim)
    EntityHealth,        // read current health (TargetInfo, ESP health bar, Priority=Health)
    EntityNameOrType,    // display name (players) or type id (mobs) for NameTags/ESP filtering
    ViewProjMatrix,      // the combined view-projection matrix this frame (ESP/Tracer/ChinaHat screen pos)
    ViewportSize,        // current render target width/height in pixels
    RenderHook,          // a hookable point in the frame loop to draw overlay geometry
    BlockIdAt,           // read the block id at a world position (Xray, Scaffold placement check, NoFall probe)
    BlockPlaceFunction,  // place/send a block placement (Scaffold)
    ContainerContents,   // read an open container's slot contents (ChestStealer)
    ContainerMoveItem,   // move/transfer a slot between inventories (ChestStealer)
    ContainerClose,      // close the currently open container (ChestStealer)
    LocalInputState,     // read current movement keys / look input this tick (AutoSprint, Scaffold tower)
};

inline const char* needName(Need n) {
    switch (n) {
        case Need::LocalPlayerPtr: return "LocalPlayerPtr";
        case Need::EntityList: return "EntityList";
        case Need::EntityIsAlive: return "EntityIsAlive";
        case Need::AttackFunction: return "AttackFunction";
        case Need::EntityPositionRW: return "EntityPositionRW";
        case Need::EntityVelocityW: return "EntityVelocityW";
        case Need::EntityRotationRW: return "EntityRotationRW";
        case Need::EntityHealth: return "EntityHealth";
        case Need::EntityNameOrType: return "EntityNameOrType";
        case Need::ViewProjMatrix: return "ViewProjMatrix";
        case Need::ViewportSize: return "ViewportSize";
        case Need::RenderHook: return "RenderHook";
        case Need::BlockIdAt: return "BlockIdAt";
        case Need::BlockPlaceFunction: return "BlockPlaceFunction";
        case Need::ContainerContents: return "ContainerContents";
        case Need::ContainerMoveItem: return "ContainerMoveItem";
        case Need::ContainerClose: return "ContainerClose";
        case Need::LocalInputState: return "LocalInputState";
    }
    return "?";
}

// Central registry: fill these in once real values are extracted from the 26.62 binary.
class Resolver {
public:
    static Resolver& instance() {
        static Resolver r;
        return r;
    }

    Resolved& slot(Need n) {
        std::lock_guard<std::mutex> lock(mutex_);
        return table_[n];
    }

    bool isSet(Need n) {
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = table_.find(n);
        return it != table_.end() && it->second.isSet();
    }

    // Names of every Need in `mask` that is still Unset, comma separated, empty if all are set.
    std::string missing(const std::vector<Need>& mask) {
        std::string out;
        for (Need n : mask) {
            if (!isSet(n)) {
                if (!out.empty()) out += ", ";
                out += needName(n);
            }
        }
        return out;
    }

private:
    std::mutex mutex_;
    std::unordered_map<Need, Resolved> table_;
};

// ---------------------------------------------------------------- validated reads
// Every function below is a thin, honest wrapper: it checks the module identity/size invariant
// the caller supplies, refuses null/implausible results, and returns std::nullopt rather than a
// zeroed struct on failure, so "no data" is never confused with "data that happens to be zero".

struct EntitySnapshot {
    uint64_t handle = 0;         // opaque identity for this entity this frame; never a raw pointer the UI stores
    gm::Vec3 feet;
    float health = -1;           // -1 means "not read"
    bool isPlayer = false;
    std::string nameOrType;
};

struct LocalPlayerSnapshot {
    gm::Vec3 eye;
    float yaw = 0, pitch = 0;
    bool onGround = false;
};

// Rejects a position that cannot be a real Overworld/Nether/End coordinate. This is a plausibility
// floor, not a validation of correctness; it only catches obviously-garbage reads (NaN, torn
// reads, wildly out-of-range values from a bad pointer).
inline bool isPlausiblePosition(const gm::Vec3& v) {
    auto ok = [](float f) { return std::isfinite(f) && std::fabs(f) < 30000000.0f; };
    return ok(v.x) && ok(v.y) && ok(v.z);
}

// Module identity/size check. Call this once per frame before trusting any resolved address.
// Fill in the real expected size once you have it from your own dump; Unset -> reports unverified
// rather than silently proceeding.
struct ModuleStatus {
    bool found = false;
    bool sizeVerified = false;
    uint64_t size = 0;
};
ModuleStatus checkMinecraftImage();  // implemented in GameCore.mm against the live process

}  // namespace core
