// Render modules. None of these draw directly: Overlay.mm owns the actual canvas (UIKit/Metal),
// so each module here only computes WHERE and WHAT to draw and exposes it through small getters,
// the same pattern KillAura's ringWorldPos() uses in CombatModules.mm. This keeps drawing code in
// one place and keeps this file's logic checkable without a canvas.
#include <mutex>
#include <unordered_map>

#include "GameInterface.h"
#include "GameMath.h"
#include "ModuleBase.h"
#include "RenderData.h"

using namespace core;
using namespace gm;

// ---- ESP: screen-space boxes around candidates, color/style driven by the GUI Color module.
// Publishes through RenderData::espBoxes so the overlay canvas can draw it without needing this
// class's full definition (see RenderData.h for why).
class ModuleEsp : public Module {
public:
    ModuleEsp()
        : Module("ESP", Category::Render,
                 {Need::EntityList, Need::ViewProjMatrix, Need::ViewportSize, Need::EntityHealth}) {
        addChoice("Style", {"Box", "Corners"}, 0);
        addToggle("Players", true);
        addToggle("Mobs", false);
        addSlider("Range", 64, 8, 128);
        RenderData::instance().espBoxes = [this] { return computeBoxes(); };
    }
    std::vector<EspBox> computeBoxes() const {
        std::vector<EspBox> out;
        auto& gi = GameInterface::instance();
        auto vp = gi.getViewProjMatrix(); auto vs = gi.getViewportSize();
        if (!vp || !vs) return out;
        for (auto& e : gi.getEntities()) {
            if (e.isPlayer && !setting("Players")->asBool()) continue;
            if (!e.isPlayer && !setting("Mobs")->asBool()) continue;
            AABB box = AABB::fromFeet(e.feet, 0.6f, 1.8f, 0.05f);
            ScreenPoint a = worldToScreen(*vp, box.min, vs->first, vs->second);
            ScreenPoint b = worldToScreen(*vp, Vec3{box.max.x, box.max.y, box.min.z}, vs->first, vs->second);
            if (!a.onScreen && !b.onScreen) continue;
            out.push_back({e.handle, a, b, e.health, e.isPlayer});
        }
        return out;
    }
};

// ---- ChinaHat: a cone of markers above the player's own head, screen-space, same as the
// particle-ring idea but drawn by Overlay instead of spawned as a real particle (no packet layer
// here to request one).
class ModuleChinaHat : public Module {
public:
    ModuleChinaHat()
        : Module("ChinaHat", Category::Render, {Need::LocalPlayerPtr, Need::ViewProjMatrix, Need::ViewportSize}) {
        addSlider("Radius", 0.6f, 0.2f, 1.2f);
        addSlider("Height", 0.35f, 0.1f, 0.8f);
        RenderData::instance().chinaHatHeadWorldPos = [this] { return enabled() && ready() ? headWorldPos() : std::nullopt; };
    }
    std::optional<Vec3> headWorldPos() const {
        auto lp = GameInterface::instance().getLocalPlayer();
        if (!lp) return std::nullopt;
        return Vec3{lp->eye.x, lp->eye.y + 0.1f, lp->eye.z};
    }
};

// ---- Tracers: a line from screen-bottom-center to each candidate's screen position.
class ModuleTracers : public Module {
public:
    ModuleTracers()
        : Module("Tracers", Category::Render, {Need::EntityList, Need::ViewProjMatrix, Need::ViewportSize}) {
        addToggle("Players", true);
        addToggle("Mobs", false);
        RenderData::instance().tracerPoints = [this] { return computePoints(); };
    }
    std::vector<ScreenPoint> computePoints() const {
        std::vector<ScreenPoint> out;
        auto& gi = GameInterface::instance();
        auto vp = gi.getViewProjMatrix(); auto vs = gi.getViewportSize();
        if (!vp || !vs) return out;
        for (auto& e : gi.getEntities()) {
            if (e.isPlayer && !setting("Players")->asBool()) continue;
            if (!e.isPlayer && !setting("Mobs")->asBool()) continue;
            ScreenPoint p = worldToScreen(*vp, Vec3{e.feet.x, e.feet.y + 0.9f, e.feet.z}, vs->first, vs->second);
            if (p.onScreen) out.push_back(p);
        }
        return out;
    }
};

// NameTags and TargetInfo hold their settings now; wiring their draw data into RenderData (one
// more lambda each, same pattern as ESP/Tracers above) is a short follow-up once ESP's own text
// layout is settled, since all three share the same screen-projection and label-drawing code.
class ModuleNameTags : public Module {
public:
    ModuleNameTags()
        : Module("NameTags", Category::Render,
                 {Need::EntityList, Need::ViewProjMatrix, Need::ViewportSize, Need::EntityHealth, Need::EntityNameOrType}) {
        addToggle("Health", true);
        addToggle("Distance", true);
    }
};

// TargetInfo shows whatever KillAura is currently aiming at, via RenderData::killAuraRingWorldPos,
// so the two never disagree about who "the target" is.
class ModuleTargetInfo : public Module {
public:
    ModuleTargetInfo()
        : Module("TargetInfo", Category::Render, {Need::ViewProjMatrix, Need::ViewportSize, Need::EntityHealth}) {
        addToggle("Health", true);
        addToggle("Distance", true);
    }
};

class ModuleHitEffects : public Module {
public:
    ModuleHitEffects() : Module("HitEffects", Category::Render, {Need::ViewProjMatrix, Need::ViewportSize}) {
        addChoice("Effect", {"Spark", "Burst", "Ring"}, 0);
    }
    void onEnable() override {
        GameInterface::instance().installAttackLandedHook([this](uint64_t, Vec3 hitPoint) {
            std::lock_guard<std::mutex> lock(mutex_);
            pending_.push_back(hitPoint);
        });
        RenderData::instance().drainHitEffects = [this] { return drainPending(); };
    }
    std::vector<Vec3> drainPending() {
        std::lock_guard<std::mutex> lock(mutex_);
        auto out = std::move(pending_);
        pending_.clear();
        return out;
    }
private:
    std::mutex mutex_;
    std::vector<Vec3> pending_;
};

// ---- Xray: drawn as an ESP-style overlay box around matching ore blocks in a radius, rather
// than rewriting the terrain mesh (a different, deeper hook this build doesn't have). Each ore's
// toggle is its own Setting so new ones are easy to add without touching the scan logic.
class ModuleXray : public Module {
public:
    ModuleXray()
        : Module("Xray", Category::Render, {Need::BlockIdAt, Need::LocalPlayerPtr, Need::ViewProjMatrix, Need::ViewportSize}) {
        addSlider("Radius", 10, 4, 16);
        coal_ = addToggle("Coal", false);
        iron_ = addToggle("Iron", false);
        gold_ = addToggle("Gold", true);
        diamond_ = addToggle("Diamond", true);
        emerald_ = addToggle("Emerald", true);
        redstone_ = addToggle("Redstone", false);
        lapis_ = addToggle("Lapis", false);
    }
    // Real ore block ids for 26.62 are Unset until wired; this function only decides which of the
    // *resolved* ids (if any) the current toggles select, it never invents an id itself.
    std::vector<int32_t> selectedOreIds(const std::unordered_map<std::string, int32_t>& resolvedOreIds) const {
        std::vector<int32_t> ids;
        auto add = [&](Setting* s, const char* key) {
            if (!s->asBool()) return;
            auto it = resolvedOreIds.find(key);
            if (it != resolvedOreIds.end()) ids.push_back(it->second);
        };
        add(coal_, "coal"); add(iron_, "iron"); add(gold_, "gold");
        add(diamond_, "diamond"); add(emerald_, "emerald"); add(redstone_, "redstone"); add(lapis_, "lapis");
        return ids;
    }
private:
    Setting *coal_, *iron_, *gold_, *diamond_, *emerald_, *redstone_, *lapis_;
};

void RegisterRenderModules() {
    auto& reg = ModuleRegistry::instance();
    reg.add(std::make_unique<ModuleEsp>());
    reg.add(std::make_unique<ModuleChinaHat>());
    reg.add(std::make_unique<ModuleTracers>());
    reg.add(std::make_unique<ModuleNameTags>());
    reg.add(std::make_unique<ModuleTargetInfo>());
    reg.add(std::make_unique<ModuleHitEffects>());
    reg.add(std::make_unique<ModuleXray>());
}
