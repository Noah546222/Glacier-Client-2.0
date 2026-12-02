# Finding each Need on minecraftpe 26.62

Bedrock's client (`minecraftpe`) is a hand-written C++ engine with no public SDK dumper, so there's
no Dumper-7/Il2CppDumper shortcut here. Everything below is the generic "unknown engine" chain:
strings → the renderer's matrix uploads → the input path → outward from scanner hits, applied to
each `Need`. Confirm every result in ReClass.NET or by single-stepping before wiring it into
`GameInterface.h`. Work on the *decrypted* `minecraftpe` binary you already have from your
jailbroken phone.

## Need::ViewProjMatrix / Need::ViewportSize
Start here, it's usually the easiest anchor. Minecraft renders with Vulkan/Metal(iOS uses a Vulkan
translation layer or Metal directly, depending on build). Set a breakpoint or trace on the uniform
buffer upload call that happens once per frame with a 64-float (4x4 matrix) payload. In Ghidra,
search for functions that `memcpy` or write exactly 64 or 128 contiguous floats into a mapped
buffer right before a draw call; that's almost always the view-projection (and sometimes a second
matrix for shadow/UI). Confirm by reading the matrix while standing still and facing a known
block: project that block's world position through your candidate matrix by hand and see if the
result matches the center of your screen.

## Need::LocalPlayerPtr
Trace from the HUD: Minecraft draws your own health/hunger every frame. xref the texture or font
draw calls used for the hunger bar, walk up the call stack until you find a function reading a
"local player" singleton or an "owner" field off a game-session object. That pointer, once you
find where it's cached (often a static or a field a few dereferences off a known singleton like
`ClientInstance` or `LocalPlayer`), is this Need.

## Need::EntityList
From `LocalPlayerPtr`, the entity list is usually a sibling: a `Level`/`World`-ish object the local
player also points to holds a map or vector of all spawned entities. Confirm by counting entries
while alone vs. with mobs nearby, and by reading one entry's position and comparing to where a mob
visibly stands.

## Need::EntityIsAlive / Need::EntityHealth / Need::EntityNameOrType
These are fields on the same entity struct `EntityList` walks. Health is a float that visibly
drops when you take damage in-game while you watch it in a memory viewer; name/type is usually a
short string or numeric type id near the health field. `EntityIsAlive` can often just be "the
entity is still reachable from `EntityList` this tick and its health > 0", so it may not need its
own separate address at all.

## Need::EntityPositionRW / Need::EntityRotationRW / Need::EntityVelocityW
Position: xref whatever renders the entity's model, the matrix built for its model transform
reads position+rotation directly. Velocity: in Ghidra, look for the physics/tick function that
adds a velocity field to position every tick (classic "position += velocity" pattern); that
field, written back, is `EntityVelocityW`. Confirm writes by setting it to a large upward value
and watching the character actually launch in-game.

## Need::AttackFunction
Trace the "hit" animation and damage number popup backward to the function that's called when you
left-click/tap an entity in range; it typically takes the local player entity and a target entity
pointer. Confirm by calling it on a target far away (after wiring EntityList) and watching for a
damage indicator, run this only on a private/offline world first.

## Need::RenderHook
Any function called once per frame, right before or after the main scene draw, that you can
detour (inline hook or `interpose`) to run your own drawing code. The same function you found for
`ViewProjMatrix` is a common hook point: right after it reads the matrix, you have everything ESP
needs for that frame.

## Need::BlockIdAt / Need::BlockPlaceFunction
`BlockIdAt`: trace from the block-breaking code (the function called when you hold down on a
block) to the chunk-storage lookup it uses to read the id there; that lookup, called read-only, is
this Need. `BlockPlaceFunction`: the sibling function called on a right-click/tap placement,
confirm by placing a block the normal way with a debugger attached and watching which function
runs.

## Need::ContainerContents / Need::ContainerMoveItem / Need::ContainerClose
Open any chest and trace the UI code that lists its slots; the data source it reads from is
`ContainerContents`. The function that runs when you tap-to-transfer an item is
`ContainerMoveItem`. Closing the chest UI calls `ContainerClose`.

## Need::LocalInputState
Trace from `PlayerAuthInputPacket` construction (it's sent to the server every tick with your
current input flags) backward to wherever those flags are read from local input state before
being packed; that's the struct/fields this Need wants.

---

Once you have a real value for any of these, fill it into a small table at the top of
`GameCore.mm` (one line per `Need`, address + its kind: file offset, RVA, or runtime VA, plus a
one-line source note), and wire the matching `GameInterface` field in `GameCore.mm` to a shim that
actually reads/writes it. Until then every module needing it stays visibly locked in the menu.
