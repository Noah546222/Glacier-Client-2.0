// These four don't touch the game at all, so each has an empty Need list and is therefore never
// locked: Overlay.mm reads their settings directly to drive its own look (accent color, card
// style, glow/blur/animation), and the ArrayList card reads ModuleRegistry to list what's on.
#include "ModuleBase.h"

using namespace core;

class ModuleArrayList : public Module {
public:
    ModuleArrayList() : Module("ArrayList", Category::Other, {}) {
        addToggle("Enabled", true);
        addChoice("Style", {"Simple", "Shadowed", "Outlined"}, 0);
    }
};

class ModuleGuiColor : public Module {
public:
    ModuleGuiColor() : Module("GuiColor", Category::Other, {}) {
        // Stored as 0-255 per channel; Overlay.mm turns this into its accent UIColor.
        addSlider("Red", 70, 0, 255);
        addSlider("Green", 150, 0, 255);
        addSlider("Blue", 255, 0, 255);
    }
};

class ModuleGuiStyle : public Module {
public:
    ModuleGuiStyle() : Module("GuiStyle", Category::Other, {}) {
        // Populated with real named styles once the reference GUI is in hand; "Default" is this
        // build's own liquid-glass layout.
        addChoice("Layout", {"Default"}, 0);
    }
};

class ModuleGuiAdjustments : public Module {
public:
    ModuleGuiAdjustments() : Module("GuiAdjustments", Category::Other, {}) {
        addToggle("Glow", true);
        addToggle("BlurBackground", true);
        addToggle("OpenAnimation", true);
    }
};

void RegisterOtherModules() {
    auto& reg = ModuleRegistry::instance();
    reg.add(std::make_unique<ModuleArrayList>());
    reg.add(std::make_unique<ModuleGuiColor>());
    reg.add(std::make_unique<ModuleGuiStyle>());
    reg.add(std::make_unique<ModuleGuiAdjustments>());
}
