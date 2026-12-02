#include "GameInterface.h"
#include "GameMath.h"
#include "ModuleBase.h"

using namespace core;
using namespace gm;

class ModuleFly : public Module {
public:
    ModuleFly()
        : Module("Fly", Category::Movement,
                 {Need::LocalPlayerPtr, Need::EntityVelocityW, Need::LocalInputState}) {
        addSlider("Speed", 0.5f, 0.1f, 3.0f);
        addSlider("VerticalSpeed", 0.5f, 0.1f, 2.0f);
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); auto input = gi.getLocalInput();
        if (!lp || !input) return;
        float speed = setting("Speed")->floatValue.load();
        float vSpeed = setting("VerticalSpeed")->floatValue.load();
        Vec3 dir = lookDirection(lp->yaw, 0);  // horizontal only; vertical handled by jump/sneak below
        float vy = input->jumpHeld ? vSpeed : (input->sneaking ? -vSpeed : 0.0f);
        bool moving = input->forward;
        gi.setLocalVelocity(Vec3{moving ? dir.x * speed : 0.0f, vy, moving ? dir.z * speed : 0.0f});
    }
};

class ModuleAirJump : public Module {
public:
    ModuleAirJump()
        : Module("AirJump", Category::Movement, {Need::LocalPlayerPtr, Need::EntityVelocityW, Need::LocalInputState}) {
        addSlider("JumpHeight", 0.42f, 0.2f, 1.0f);
        addSlider("MaxJumps", 1, 0, 5);  // 0 means unlimited
    }
    void onDisable() override { jumpsUsed_ = 0; wasHeld_ = false; }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); auto input = gi.getLocalInput();
        if (!lp || !input) return;
        if (lp->onGround) jumpsUsed_ = 0;
        bool pressed = input->jumpHeld && !wasHeld_;
        wasHeld_ = input->jumpHeld;
        if (!pressed || lp->onGround) return;
        int maxJumps = (int)setting("MaxJumps")->floatValue.load();
        if (maxJumps > 0 && jumpsUsed_ >= maxJumps) return;
        jumpsUsed_++;
        gi.setLocalVelocity(Vec3{0, setting("JumpHeight")->floatValue.load(), 0});
    }
private:
    int jumpsUsed_ = 0;
    bool wasHeld_ = false;
};

class ModuleSpeed : public Module {
public:
    ModuleSpeed()
        : Module("Speed", Category::Movement, {Need::LocalPlayerPtr, Need::EntityVelocityW, Need::LocalInputState}) {
        addSlider("Speed", 0.4f, 0.1f, 2.0f);
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto lp = gi.getLocalPlayer(); auto input = gi.getLocalInput();
        if (!lp || !input || !input->forward) return;
        Vec3 dir = lookDirection(lp->yaw, 0);
        float speed = setting("Speed")->floatValue.load();
        gi.setLocalVelocity(Vec3{dir.x * speed, 0, dir.z * speed});
    }
};

class ModuleAutoSprint : public Module {
public:
    ModuleAutoSprint() : Module("AutoSprint", Category::Movement, {Need::LocalInputState}) {
        addToggle("WhileSneaking", false);
    }
    void onTick() override {
        auto& gi = GameInterface::instance();
        auto input = gi.getLocalInput();
        if (!input) return;
        bool shouldSprint = input->forward && (setting("WhileSneaking")->asBool() || !input->sneaking);
        gi.setSprinting(shouldSprint);
    }
};

void RegisterMovementModules() {
    auto& reg = ModuleRegistry::instance();
    reg.add(std::make_unique<ModuleFly>());
    reg.add(std::make_unique<ModuleAirJump>());
    reg.add(std::make_unique<ModuleSpeed>());
    reg.add(std::make_unique<ModuleAutoSprint>());
}
