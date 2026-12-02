#pragma once
// The overlay canvas (Overlay.mm) needs per-module computed draw data, but it shouldn't have to
// downcast ModuleRegistry's Module* back to a concrete module class to get it (that would need an
// extra public header just to make the concrete type complete at the call site, for no real
// benefit). Instead each render-ish module registers a callback here once, in its constructor or
// onEnable(), and the canvas just calls whichever callback is non-null. Neither side needs the
// other's full class definition.
#include <functional>
#include <optional>
#include <vector>

#include "GameMath.h"

namespace core {

struct EspBox {
    uint64_t handle;
    gm::ScreenPoint topLeft, bottomRight;
    float health;
    bool isPlayer;
};

class RenderData {
public:
    static RenderData& instance() {
        static RenderData r;
        return r;
    }

    std::function<std::vector<EspBox>()> espBoxes;
    std::function<std::vector<gm::ScreenPoint>()> tracerPoints;
    std::function<std::optional<gm::Vec3>()> killAuraRingWorldPos;
    std::function<std::optional<gm::Vec3>()> chinaHatHeadWorldPos;
    std::function<std::vector<gm::Vec3>()> drainHitEffects;
};

}  // namespace core
