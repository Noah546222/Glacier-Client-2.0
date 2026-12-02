#pragma once
// Every module calls the game ONLY through this table. Each field starts null. Wiring a field
// means: you found the real function/field on 26.62 (see SIGNATURE_RECIPES.md), confirmed it in
// ReClass or by stepping through it in a debugger, and installed a small C++ shim here that calls
// it. Until a field is wired, every module that needs it stays visibly locked (see Modules.mm);
// nothing silently does a null-pointer call or acts on a guessed layout.
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "GameCore.h"
#include "GameMath.h"

namespace core {

struct GameInterface {
    static GameInterface& instance();

    // Snapshot of the local player this frame, or nullopt if the read failed or looked implausible.
    std::function<std::optional<LocalPlayerSnapshot>()> getLocalPlayer;

    // All candidate entities this frame (players + optionally mobs), already position-validated.
    std::function<std::vector<EntitySnapshot>()> getEntities;

    // Sends a real melee attack against the entity identified by `handle`.
    // `silent` means: do not also turn the player's visible body rotation, only the aim used for
    // the hit test / packet, if the game's own attack call allows separating the two.
    std::function<bool(uint64_t handle, bool silent)> attack;

    // Overwrites the local player's rotation this tick (yaw, pitch in degrees).
    std::function<void(float yaw, float pitch)> setLocalRotation;

    // Overwrites the local player's velocity this tick, in blocks/tick on each axis.
    std::function<void(gm::Vec3 velocity)> setLocalVelocity;

    // Teleports/sets the local player's position directly (Phase, AntiVoid, Scaffold tower-assist).
    std::function<void(gm::Vec3 position)> setLocalPosition;

    // The combined view-projection matrix and viewport size for this frame, for world->screen.
    std::function<std::optional<gm::Mat4>()> getViewProjMatrix;
    std::function<std::optional<std::pair<float, float>>()> getViewportSize;

    // Block id at an integer world position, or nullopt if that chunk isn't loaded/readable.
    std::function<std::optional<int32_t>(int x, int y, int z)> getBlockIdAt;
    // The id Xray should treat as "see-through" once the real air id is confirmed.
    std::optional<int32_t> airBlockId;

    // Sends a block placement at `pos` against face `face` (0=down,1=up,2..5=N/S/W/E, matching
    // Bedrock's own face enum; CONFIRM against the real packet enum before relying on this).
    std::function<bool(int x, int y, int z, int face)> placeBlock;

    // Chest/container helpers for ChestStealer.
    struct ContainerSlot { int32_t itemId = 0; int32_t count = 0; };
    std::function<std::optional<std::vector<ContainerSlot>>()> getOpenContainerContents;
    std::function<bool(int fromSlot, int toSlot)> moveContainerItem;
    std::function<void()> closeOpenContainer;

    // Current held movement input this tick, for AutoSprint and Scaffold's tower-jump gating.
    struct InputState { bool forward = false, jumpHeld = false, sneaking = false; };
    std::function<std::optional<InputState>()> getLocalInput;

    // One place to hang an overlay draw callback off the real frame loop (ESP/Tracer/ChinaHat/
    // NameTags/TargetInfo all draw through this, never through their own separate hook).
    std::function<void(std::function<void()> drawEachFrame)> installRenderHook;

    // Called once per tick with the velocity about to be applied to the local player, before it
    // takes effect; a handler may return a replacement to clamp or scale it. Used by NoFall
    // (clamp downward speed) and Velocity (scale server-applied knockback).
    std::function<void(std::function<gm::Vec3(gm::Vec3 incoming)> onLocalVelocityTick)> installVelocityHook;

    // Called whenever the local player's own attack actually lands on a target, with the target's
    // handle and the point it hit. Used by HitEffects.
    std::function<void(std::function<void(uint64_t targetHandle, gm::Vec3 hitPoint)> onAttackLanded)> installAttackLandedHook;

    // Sets whether the local player is sprinting, independent of which keys are held.
    std::function<void(bool sprinting)> setSprinting;
};

}  // namespace core
