#include <chrono>
#include <cmath>

#include "GameInterface.h"
#include "GameMath.h"
#include "ModuleBase.h"

using namespace core;
using namespace gm;

class ModuleAntiVoid : public Module {
public:
    ModuleAntiVoid()
        : Module("AntiVoid", Category::Player,
                 {Need::LocalPlayerPtr, Need::EntityPositionRW, Need::BlockIdAt}) {
        addSlider("FallDistance", 8, 3, 30);
    }
    void onDisable() override { hasSafe_ = false; }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); if (!lp) return;
        int bx = (int)std::floor(lp->eye.x), bz = (int)std::floor(lp->eye.z);
        int belowY = (int)std::floor(lp->eye.y - 1.62f - 0.01f);
        auto air = gi.airBlockId;
        auto below = gi.getBlockIdAt(bx, belowY, bz);
        bool standingOnSolid = below && air && *below != *air;
        if (lp->onGround && standingOnSolid) {
            safePos_ = lp->eye; hasSafe_ = true;
            return;
        }
        if (!hasSafe_) return;
        if (safePos_.y - lp->eye.y < setting("FallDistance")->floatValue.load()) return;
        bool anySolidBelow = false;
        for (int dy = 1; dy <= 48 && !anySolidBelow; ++dy) {
            auto b = gi.getBlockIdAt(bx, belowY - dy, bz);
            if (b && air && *b != *air) anySolidBelow = true;
        }
        if (anySolidBelow) return;
        gi.setLocalPosition(safePos_);
    }
private:
    Vec3 safePos_{};
    bool hasSafe_ = false;
};

class ModuleChestStealer : public Module {
public:
    ModuleChestStealer()
        : Module("ChestStealer", Category::Player,
                 {Need::ContainerContents, Need::ContainerMoveItem, Need::ContainerClose}) {
        addSlider("DelayMs", 90, 0, 1000);
    }
    void onDisable() override { lastMoveMs_ = 0; }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto contents = gi.getOpenContainerContents();
        if (!contents || contents->empty()) return;
        double now = nowMs();
        if (now - lastMoveMs_ < setting("DelayMs")->floatValue.load()) return;
        for (size_t i = 0; i < contents->size(); ++i) {
            if ((*contents)[i].count <= 0) continue;
            if (gi.moveContainerItem((int)i, -1)) {  // -1: "first free slot", resolved on the game side
                lastMoveMs_ = now;
                return;
            }
        }
        gi.closeOpenContainer();
    }
private:
    static double nowMs() {
        using namespace std::chrono;
        return duration_cast<duration<double, std::milli>>(steady_clock::now().time_since_epoch()).count();
    }
    double lastMoveMs_ = 0;
};

class ModuleScaffold : public Module {
public:
    ModuleScaffold()
        : Module("Scaffold", Category::Player,
                 {Need::LocalPlayerPtr, Need::BlockIdAt, Need::BlockPlaceFunction, Need::EntityVelocityW, Need::LocalInputState}) {
        addToggle("Tower", true);
        addSlider("TowerSpeed", 0.42f, 0.2f, 0.6f);
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); if (!lp) return;
        int bx = (int)std::floor(lp->eye.x), bz = (int)std::floor(lp->eye.z);
        int belowY = (int)std::floor(lp->eye.y - 1.62f - 0.01f);
        auto air = gi.airBlockId;
        auto below = gi.getBlockIdAt(bx, belowY, bz);
        bool placed = false;
        if (below && air && *below == *air) placed = gi.placeBlock(bx, belowY, bz, /*face=*/1 /*up, from the block below*/);
        if (!setting("Tower")->asBool()) return;
        auto input = gi.getLocalInput();
        if (input && input->jumpHeld && (placed || lp->onGround)) {
            gi.setLocalVelocity(Vec3{0, setting("TowerSpeed")->floatValue.load(), 0});
        }
    }
};

class ModuleNoFall : public Module {
public:
    ModuleNoFall() : Module("NoFall", Category::Player, {Need::EntityVelocityW}) {
        addSlider("MaxFallSpeed", 0.15f, 0.05f, 0.6f);
    }
    void onEnable() override {
        GameInterface::instance().installVelocityHook([this](Vec3 in) {
            float maxDown = setting("MaxFallSpeed")->floatValue.load();
            if (in.y < -maxDown) in.y = -maxDown;
            return in;
        });
    }
};

class ModulePhase : public Module {
public:
    ModulePhase()
        : Module("Phase", Category::Player, {Need::LocalPlayerPtr, Need::EntityPositionRW, Need::BlockIdAt}) {
        addSlider("Step", 0.35f, 0.1f, 1.0f);
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); if (!lp) return;
        Vec3 dir = lookDirection(lp->yaw, 0);
        float step = setting("Step")->floatValue.load();
        int probeX = (int)std::floor(lp->eye.x + dir.x * 0.6f);
        int probeZ = (int)std::floor(lp->eye.z + dir.z * 0.6f);
        int feetY = (int)std::floor(lp->eye.y - 1.62f);
        auto air = gi.airBlockId;
        auto b1 = gi.getBlockIdAt(probeX, feetY, probeZ);
        auto b2 = gi.getBlockIdAt(probeX, feetY + 1, probeZ);
        bool blocked = (b1 && air && *b1 != *air) || (b2 && air && *b2 != *air);
        if (!blocked) return;
        gi.setLocalPosition(Vec3{lp->eye.x + dir.x * step, lp->eye.y, lp->eye.z + dir.z * step});
    }
};

void RegisterPlayerModules() {
    auto& reg = ModuleRegistry::instance();
    reg.add(std::make_unique<ModuleAntiVoid>());
    reg.add(std::make_unique<ModuleChestStealer>());
    reg.add(std::make_unique<ModuleScaffold>());
    reg.add(std::make_unique<ModuleNoFall>());
    reg.add(std::make_unique<ModulePhase>());
}
