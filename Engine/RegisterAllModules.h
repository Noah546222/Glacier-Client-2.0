#pragma once
// One declaration per category file; call RegisterAllModules() exactly once at process start,
// before anything reads ModuleRegistry::instance().
void RegisterCombatModules();
void RegisterRenderModules();
void RegisterMovementModules();
void RegisterPlayerModules();
void RegisterOtherModules();

inline void RegisterAllModules() {
    RegisterCombatModules();
    RegisterRenderModules();
    RegisterMovementModules();
    RegisterPlayerModules();
    RegisterOtherModules();
}
