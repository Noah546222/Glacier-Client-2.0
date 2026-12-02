// Combat modules. Shared idea: HitBoxes and Reach don't attack on their own, they publish the
// expand/reach values that AutoClicker and KillAura read, exactly like a real client's settings
// would be shared, so the person only sets a hitbox size once.
#include <chrono>

#include "GameInterface.h"
#include "GameMath.h"
#include "ModuleBase.h"
#include "RenderData.h"

using namespace core;
using namespace gm;

namespace {

double nowMs() {
    using namespace std::chrono;
    return duration_cast<duration<double, std::milli>>(steady_clock::now().time_since_epoch()).count();
}

float sharedHitboxExpand() {
    auto* m = ModuleRegistry::instance().find("HitBoxes");
    return (m && m->enabled() && m->ready()) ? m->setting("Size")->floatValue.load() : 0.0f;
}
float sharedReach() {
    auto* m = ModuleRegistry::instance().find("Reach");
    if (m && m->enabled() && m->ready()) return m->setting("Distance")->floatValue.load();
    return 3.0f;  // vanilla-ish default when Reach itself is off; UNCALIBRATED
}

std::optional<std::pair<uint64_t, float>> rayPickTarget(float reach, float expand, bool includeMobs) {
    auto& gi = GameInterface::instance();
    auto lp = gi.getLocalPlayer ? gi.getLocalPlayer() : std::nullopt;
    if (!lp) return std::nullopt;
    Vec3 dir = lookDirection(lp->yaw, lp->pitch);
    std::optional<std::pair<uint64_t, float>> best;
    for (const auto& e : gi.getEntities ? gi.getEntities() : std::vector<EntitySnapshot>{}) {
        if (!includeMobs && !e.isPlayer) continue;
        AABB box = AABB::fromFeet(e.feet, 0.6f, 1.8f, expand);
        float dist;
        if (rayIntersectsAABB(lp->eye, dir, box, dist) && dist <= reach) {
            if (!best || dist < best->second) best = {e.handle, dist};
        }
    }
    return best;
}

}  // namespace

class ModuleTargetStrafe : public Module {
public:
    ModuleTargetStrafe()
        : Module("TargetStrafe", Category::Combat,
                 {Need::LocalPlayerPtr, Need::EntityList, Need::EntityVelocityW}) {
        addSlider("Speed", 0.28f, 0.05f, 1.0f);
        addSlider("Radius", 2.5f, 1.0f, 6.0f);
        addToggle("Clockwise", true);
        addToggle("OnlyWithTarget", true);  // orbit the KillAura target if one exists, else nearest
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); if (!lp) return;

        Vec3 pivotFeet;
        bool havePivot = false;
        auto& renderData = RenderData::instance();
        if (setting("OnlyWithTarget")->asBool()) {
            // Only orbit a target KillAura is actively locked onto; if it has none, do nothing
            // this tick rather than silently falling back to "nearest entity".
            auto ring = renderData.killAuraRingWorldPos ? renderData.killAuraRingWorldPos() : std::nullopt;
            if (!ring) return;
            pivotFeet = *ring; havePivot = true;
        } else {
            float best = 1e9f;
            for (auto& e : gi.getEntities()) {
                float d = distancePointToAABB(lp->eye, AABB::fromFeet(e.feet, 0.6f, 1.8f, 0));
                if (d < best) { best = d; pivotFeet = e.feet; havePivot = true; }
            }
        }
        if (!havePivot) return;

        float radius = setting("Radius")->floatValue.load();
        float speed = setting("Speed")->floatValue.load();
        bool cw = setting("Clockwise")->asBool();
        Vec3 dir = strafeDirection(lp->eye, pivotFeet, radius, cw, 0.6f);
        gi.setLocalVelocity(Vec3{dir.x * speed, 0, dir.z * speed});
    }
};

class ModuleAutoClicker : public Module {
public:
    ModuleAutoClicker()
        : Module("AutoClicker", Category::Combat,
                 {Need::LocalPlayerPtr, Need::EntityList, Need::AttackFunction}),
          gate_(8.0f) {
        addSlider("CPS", 8, 1, 20);
        addToggle("AttackMobs", false);
    }
    void onTick() override {
        gate_.setRate(setting("CPS")->floatValue.load());
        double now = nowMs();
        if (!gate_.ready(now)) return;
        auto hit = rayPickTarget(sharedReach(), sharedHitboxExpand(), setting("AttackMobs")->asBool());
        if (!hit) return;
        if (GameInterface::instance().attack(hit->first, false)) gate_.fire(now);
    }
private:
    RateGate gate_;
};

class ModuleAimAssist : public Module {
public:
    ModuleAimAssist()
        : Module("AimAssist", Category::Combat,
                 {Need::LocalPlayerPtr, Need::EntityList, Need::EntityRotationRW}) {
        addSlider("Range", 5.0f, 2.0f, 10.0f);
        addSlider("FOV", 70.0f, 10.0f, 180.0f);
        addSlider("Strength", 0.25f, 0.05f, 1.0f);
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); if (!lp) return;
        float range = setting("Range")->floatValue.load();
        float fov = setting("FOV")->floatValue.load();
        float strength = setting("Strength")->floatValue.load();
        const EntitySnapshot* best = nullptr; float bestAngle = fov * 0.5f;
        for (auto& e : gi.getEntities()) {
            Vec3 toTarget = Vec3{e.feet.x - lp->eye.x, e.feet.y - lp->eye.y, e.feet.z - lp->eye.z};
            if (toTarget.length() > range) continue;
            float yaw = std::atan2(-toTarget.x, toTarget.z) * 180.0f / (float)M_PI;
            float diff = std::fabs(angleDifferenceDeg(yaw, lp->yaw));
            if (diff < bestAngle) { bestAngle = diff; best = &e; }
        }
        if (!best) return;
        Vec3 toTarget = Vec3{best->feet.x - lp->eye.x, best->feet.y + 0.9f - lp->eye.y, best->feet.z - lp->eye.z};
        float targetYaw = std::atan2(-toTarget.x, toTarget.z) * 180.0f / (float)M_PI;
        float targetPitch = -std::atan2(toTarget.y, std::sqrt(toTarget.x*toTarget.x + toTarget.z*toTarget.z)) * 180.0f / (float)M_PI;
        float newYaw = lp->yaw + angleDifferenceDeg(targetYaw, lp->yaw) * strength;
        float newPitch = lp->pitch + (targetPitch - lp->pitch) * strength;
        gi.setLocalRotation(newYaw, newPitch);
    }
};

// HitBoxes and Reach hold only a shared value; see sharedHitboxExpand()/sharedReach() above.
class ModuleHitBoxes : public Module {
public:
    ModuleHitBoxes() : Module("HitBoxes", Category::Combat, {}) {
        addSlider("Size", 0.2f, 0.0f, 1.0f);
    }
};
class ModuleReach : public Module {
public:
    ModuleReach() : Module("Reach", Category::Combat, {}) {
        addSlider("Distance", 4.0f, 3.0f, 6.0f);
    }
};

class ModuleVelocity : public Module {
public:
    ModuleVelocity() : Module("Velocity", Category::Combat, {Need::EntityVelocityW}) {
        addSlider("Horizontal", 0.0f, 0.0f, 100.0f);  // percent of server knockback kept
        addSlider("Vertical", 100.0f, 0.0f, 100.0f);
    }
    void onEnable() override {
        GameInterface::instance().installVelocityHook([this](Vec3 in) {
            float h = setting("Horizontal")->floatValue.load() / 100.0f;
            float v = setting("Vertical")->floatValue.load() / 100.0f;
            return Vec3{in.x * h, in.y * v, in.z * h};
        });
    }
};

class ModuleKillAura : public Module {
public:
    ModuleKillAura()
        : Module("KillAura", Category::Combat,
                 {Need::LocalPlayerPtr, Need::EntityList, Need::AttackFunction, Need::EntityRotationRW}),
          gate_(10.0f) {
        addSlider("CPS", 10, 1, 20);
        addSlider("Range", 3.5f, 2.0f, 6.0f);
        addToggle("AttackMobs", false);
        addChoice("SwordAnimation", {"Off", "On"}, 1);
        addToggle("ShowTarget", true);
        RenderData::instance().killAuraRingWorldPos = [this] { return ringWorldPos(); };
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); if (!lp) { target_ = 0; return; }
        float range = setting("Range")->floatValue.load();
        bool mobs = setting("AttackMobs")->asBool();
        const EntitySnapshot* best = nullptr; float bestDist = range;
        gm::Vec3 bestFeet{};
        for (auto& e : gi.getEntities()) {
            if (!mobs && !e.isPlayer) continue;
            float d = distancePointToAABB(lp->eye, AABB::fromFeet(e.feet, 0.6f, 1.8f, 0));
            if (d < bestDist) { bestDist = d; best = &e; bestFeet = e.feet; }
        }
        target_ = best ? best->handle : 0;
        targetFeet_ = bestFeet;
        if (!best) return;

        Vec3 aimPoint{bestFeet.x, bestFeet.y + 0.9f, bestFeet.z};
        Vec3 toTarget = Vec3{aimPoint.x - lp->eye.x, aimPoint.y - lp->eye.y, aimPoint.z - lp->eye.z};
        float yaw = std::atan2(-toTarget.x, toTarget.z) * 180.0f / (float)M_PI;
        float pitch = -std::atan2(toTarget.y, std::sqrt(toTarget.x*toTarget.x + toTarget.z*toTarget.z)) * 180.0f / (float)M_PI;
        bool silent = setting("SwordAnimation")->choiceIndex.load() == 0;
        if (!silent) gi.setLocalRotation(yaw, pitch);  // visible swing turns the body too

        gate_.setRate(setting("CPS")->floatValue.load());
        double now = nowMs();
        if (!gate_.ready(now)) return;
        if (gi.attack(best->handle, silent)) gate_.fire(now);
    }
    void onRender() override {
        if (!setting("ShowTarget")->asBool() || target_ == 0) return;
        auto& gi = GameInterface::instance();
        auto vp = gi.getViewProjMatrix(); auto vs = gi.getViewportSize();
        if (!vp || !vs) return;
        // Drawing the actual ring is Overlay's job (it owns the UIKit/Metal canvas); KillAura just
        // publishes where. See Overlay.mm's killAuraRingWorldPos().
        lastRingPos_ = Vec3{targetFeet_.x, targetFeet_.y, targetFeet_.z};
        hasRing_ = true;
    }
    std::optional<Vec3> ringWorldPos() const { return hasRing_ ? std::optional<Vec3>(lastRingPos_) : std::nullopt; }
private:
    RateGate gate_;
    uint64_t target_ = 0;
    Vec3 targetFeet_{};
    Vec3 lastRingPos_{};
    bool hasRing_ = false;
};

void RegisterCombatModules() {
    auto& reg = ModuleRegistry::instance();
    reg.add(std::make_unique<ModuleTargetStrafe>());
    reg.add(std::make_unique<ModuleAutoClicker>());
    reg.add(std::make_unique<ModuleAimAssist>());
    reg.add(std::make_unique<ModuleHitBoxes>());
    reg.add(std::make_unique<ModuleReach>());
    reg.add(std::make_unique<ModuleVelocity>());
    reg.add(std::make_unique<ModuleKillAura>());
}
