#pragma once
#include <atomic>
#include <memory>
#include <string>
#include <vector>

#include "GameCore.h"

namespace core {

enum class Category { Combat, Render, Movement, Player, Other };

struct Setting {
    enum class Kind { Toggle, Slider, Choice };
    std::string name;
    Kind kind;
    std::atomic<float> floatValue{0};   // Slider: current value. Toggle: 0/1.
    float min = 0, max = 1;             // Slider range (uncalibrated unless noted on the module)
    std::atomic<int> choiceIndex{0};
    std::vector<std::string> choices;   // Choice: option labels

    static std::unique_ptr<Setting> makeToggle(std::string name, bool def) {
        auto s = std::make_unique<Setting>();
        s->name = std::move(name); s->kind = Kind::Toggle; s->floatValue = def ? 1.f : 0.f;
        return s;
    }
    static std::unique_ptr<Setting> makeSlider(std::string name, float def, float lo, float hi) {
        auto s = std::make_unique<Setting>();
        s->name = std::move(name); s->kind = Kind::Slider; s->floatValue = def; s->min = lo; s->max = hi;
        return s;
    }
    static std::unique_ptr<Setting> makeChoice(std::string name, std::vector<std::string> opts, int def) {
        auto s = std::make_unique<Setting>();
        s->name = std::move(name); s->kind = Kind::Choice; s->choices = std::move(opts); s->choiceIndex = def;
        return s;
    }
    bool asBool() const { return floatValue.load() > 0.5f; }
};

// Every module: names itself after a game concept, declares what it needs from GameInterface,
// exposes its settings, and implements onTick()/onRender() for the parts that apply. A module
// whose needs are not all resolved is reported as locked by Modules::missingNeeds() and MUST NOT
// act; onTick/onRender should early-return in that case rather than touching GameInterface.
class Module {
public:
    Module(std::string name, Category category, std::vector<Need> needs)
        : name_(std::move(name)), category_(category), needs_(std::move(needs)) {}
    virtual ~Module() = default;

    const std::string& name() const { return name_; }
    Category category() const { return category_; }
    const std::vector<Need>& needs() const { return needs_; }
    bool enabled() const { return enabled_.load(); }
    void setEnabled(bool v) { bool was = enabled_.exchange(v); if (v && !was) onEnable(); if (!v && was) onDisable(); }

    bool ready() const { return Resolver::instance().missing(needs_).empty(); }

    Setting* setting(const std::string& n) const {
        for (auto& s : settings_) if (s->name == n) return s.get();
        return nullptr;
    }
    const std::vector<std::unique_ptr<Setting>>& settings() const { return settings_; }

    // Called once per game tick and once per render frame respectively, only ever reached when
    // enabled() && ready(); the registry (Modules.mm) enforces that, modules don't re-check.
    virtual void onTick() {}
    virtual void onRender() {}
    virtual void onEnable() {}
    virtual void onDisable() {}

protected:
    Setting* addToggle(const char* n, bool def) { settings_.push_back(Setting::makeToggle(n, def)); return settings_.back().get(); }
    Setting* addSlider(const char* n, float def, float lo, float hi) { settings_.push_back(Setting::makeSlider(n, def, lo, hi)); return settings_.back().get(); }
    Setting* addChoice(const char* n, std::vector<std::string> opts, int def) { settings_.push_back(Setting::makeChoice(n, std::move(opts), def)); return settings_.back().get(); }

private:
    std::string name_;
    Category category_;
    std::vector<Need> needs_;
    std::atomic<bool> enabled_{false};
    std::vector<std::unique_ptr<Setting>> settings_;
};

class ModuleRegistry {
public:
    static ModuleRegistry& instance() {
        static ModuleRegistry r;
        return r;
    }
    void add(std::unique_ptr<Module> m) { modules_.push_back(std::move(m)); }
    const std::vector<std::unique_ptr<Module>>& all() const { return modules_; }
    Module* find(const std::string& name) {
        for (auto& m : modules_) if (m->name() == name) return m.get();
        return nullptr;
    }
    // Runs every enabled, ready module's tick/render. Called from the real game-tick and
    // render-frame hooks once those are wired; a module that is enabled but not ready is skipped,
    // never partially run.
    void tickAll() { for (auto& m : modules_) if (m->enabled() && m->ready()) m->onTick(); }
    void renderAll() { for (auto& m : modules_) if (m->enabled() && m->ready()) m->onRender(); }

private:
    std::vector<std::unique_ptr<Module>> modules_;
};

}  // namespace core
