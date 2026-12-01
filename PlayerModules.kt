// Derived work of ProtoHax (GPL-3.0). Keep this file under GPL-3.0.
package dev.sora.relay.cheat.module.impl.pvp

import dev.sora.relay.cheat.module.CheatCategory
import dev.sora.relay.cheat.module.CheatModule
import dev.sora.relay.cheat.value.NamedChoice
import dev.sora.relay.game.GameSession
import dev.sora.relay.game.entity.EntityLocalPlayer
import dev.sora.relay.game.event.EventDimensionChange
import dev.sora.relay.game.event.EventPacketOutbound
import dev.sora.relay.game.event.EventTick
import dev.sora.relay.game.inventory.ContainerInventory
import dev.sora.relay.game.registry.isBlock
import dev.sora.relay.game.utils.constants.EnumFacing
import dev.sora.relay.game.utils.toRotation
import dev.sora.relay.game.utils.toVector3f
import dev.sora.relay.utils.timing.MillisecondTimer
import org.cloudburstmc.math.vector.Vector3f
import org.cloudburstmc.math.vector.Vector3i
import org.cloudburstmc.protocol.bedrock.data.PlayerActionType
import org.cloudburstmc.protocol.bedrock.data.PlayerAuthInputData
import org.cloudburstmc.protocol.bedrock.data.inventory.ContainerId
import org.cloudburstmc.protocol.bedrock.data.inventory.ContainerType
import org.cloudburstmc.protocol.bedrock.data.inventory.ItemData
import org.cloudburstmc.protocol.bedrock.packet.PlayerActionPacket
import org.cloudburstmc.protocol.bedrock.packet.PlayerAuthInputPacket
import org.cloudburstmc.protocol.bedrock.packet.PlayerHotbarPacket
import org.cloudburstmc.protocol.bedrock.packet.SetEntityMotionPacket
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.sin

/**
 * Remembers the last solid ground position. When the player has fallen [fallDistance] below it with no
 * block in the column underneath, the player is moved back (Teleport) or pushed up (Boost).
 * Blocks in chunks that are not loaded yet read as air, which can trigger this early.
 */
class ModuleAntiVoid : CheatModule("AntiVoid", CheatCategory.PLAYER) {

	private var fallDistance by floatValue("FallDistance", 8f, 3f..30f)
	private var mode by listValue("Mode", Mode.values(), Mode.TELEPORT)
	private var cooldownMs by intValue("CooldownMs", 1000, 200..5000)

	private var safe: Vector3f? = null
	private var lastTrigger = 0L

	override fun onDisable() {
		safe = null
	}

	private fun solidAt(session: GameSession, x: Float, y: Int, z: Float) =
		session.level.getBlockIdAt(floor(x).toInt(), y, floor(z).toInt()) != session.blockMapping.airId

	private val onTick = handle<EventTick> {
		val player = session.player
		val feetY = player.posY - PvpSupport.EYE_HEIGHT
		val belowY = floor(feetY - 0.01f).toInt()

		if (player.onGround && solidAt(session, player.posX, belowY, player.posZ)) {
			safe = Vector3f.from(player.posX, player.posY, player.posZ)
			return@handle
		}
		val anchor = safe ?: return@handle
		if (anchor.y - player.posY < fallDistance) return@handle
		if ((1..SEARCH_DEPTH).any { solidAt(session, player.posX, belowY - it, player.posZ) }) return@handle
		val now = System.currentTimeMillis()
		if (now - lastTrigger < cooldownMs) return@handle
		lastTrigger = now

		when (mode) {
			Mode.TELEPORT -> player.teleport(anchor)
			Mode.BOOST -> session.netSession.inboundPacket(SetEntityMotionPacket().apply {
				runtimeEntityId = player.runtimeEntityId
				motion = Vector3f.from(0f, BOOST_MOTION, 0f)
			})
		}
	}

	private enum class Mode(override val choiceName: String) : NamedChoice {
		TELEPORT("Teleport"), BOOST("Boost")
	}

	private companion object {
		const val SEARCH_DEPTH = 48
		const val BOOST_MOTION = 1.0f
	}
}

class ModuleChestStealer : CheatModule("ChestStealer", CheatCategory.PLAYER) {

	private val delay = intRangeValue("Delay", 60..120, 0..1000)
	private var usefulOnly by boolValue("UsefulOnly", true)
	private var closeWhenDone by boolValue("CloseWhenDone", true)
	private var closeDelay by intValue("CloseDelayMs", 150, 0..1000)

	private val timer = MillisecondTimer()
	private var wait = 0L
	private var idleSince = 0L

	private fun identifierOf(item: ItemData) = item.definition?.identifier ?: ""

	private fun isEmpty(item: ItemData) = item == ItemData.AIR || item.count <= 0

	private fun wanted(item: ItemData): Boolean {
		if (isEmpty(item)) return false
		if (!usefulOnly) return true
		val id = identifierOf(item)
		return USEFUL_MARKERS.any { id.contains(it) }
	}

	private val onTick = handle<EventTick> {
		val player = session.player
		val open = player.openContainer
		if (open !is ContainerInventory || open.type != ContainerType.CONTAINER) {
			idleSince = 0L
			return@handle
		}
		if (!timer.hasTimePassed(wait)) return@handle

		val from = open.content.indices.firstOrNull { wanted(open.content[it]) }
		val to = (0..35).firstOrNull { isEmpty(player.inventory.content[it]) }
		if (from == null || to == null) {
			// Nothing left to take (or no room). Close once the container content has actually arrived.
			if (closeWhenDone && open.content.isNotEmpty()) {
				val now = System.currentTimeMillis()
				if (idleSince == 0L) idleSince = now
				if (now - idleSince >= closeDelay) {
					PvpSupport.closeContainer(session, open.containerId)
					idleSince = 0L
				}
			}
			return@handle
		}
		idleSince = 0L
		open.moveItem(from, to, player.inventory, session)
		timer.reset()
		val range = delay.value
		wait = (range.first + Math.random() * (range.last - range.first + 1)).toLong()
	}

	private companion object {
		val USEFUL_MARKERS = listOf(
			"sword", "_axe", "helmet", "chestplate", "leggings", "boots", "shield", "bow", "arrow", "trident",
			"golden_apple", "ender_pearl", "totem", "potion", "cooked_", "bread", "apple", "netherite_ingot"
		)
	}
}

class ModuleScaffold : CheatModule("Scaffold", CheatCategory.PLAYER) {

	private var delayMs by intValue("DelayMs", 0, 0..300)
	private var expand by intValue("Expand", 1, 0..4)
	private var autoSwitch by boolValue("AutoSwitch", true)
	private var rotate by boolValue("Rotate", true)
	private var tower by boolValue("Tower", true)
	private var towerSpeed by floatValue("TowerSpeed", 0.42f, 0.2f..0.6f)
	private var swing by listValue("Swing", EntityLocalPlayer.SwingMode.values(), EntityLocalPlayer.SwingMode.BOTH)

	private val timer = MillisecondTimer()
	private val faceOrder = listOf(EnumFacing.UP, EnumFacing.NORTH, EnumFacing.SOUTH, EnumFacing.WEST, EnumFacing.EAST)

	private fun ensureBlockInHand(session: GameSession): Boolean {
		val inventory = session.player.inventory
		if (inventory.hand.isBlock()) return true
		if (!autoSwitch) return false
		val slot = inventory.searchForItem(0..8) { it.isBlock() } ?: return false
		val packet = PlayerHotbarPacket().apply {
			selectedHotbarSlot = slot
			isSelectHotbarSlot = true
			containerId = ContainerId.INVENTORY
		}
		session.sendPacket(packet)
		session.sendPacketToClient(packet)
		return false  // the held item updates on a later tick
	}

	private val onTick = handle<EventTick> {
		val player = session.player
		if (!timer.hasTimePassed(delayMs)) return@handle
		if (!ensureBlockInHand(session)) return@handle

		val level = session.level
		val air = session.blockMapping.airId
		val belowY = floor(player.posY - PvpSupport.EYE_HEIGHT - 0.01f).toInt()
		val angle = player.moveDirectionAngle
		val dx = if (angle != null) -sin(angle) else 0f
		val dz = if (angle != null) cos(angle) else 0f

		var placed = false
		for (i in 0..expand) {
			val pos = Vector3i.from(floor(player.posX + dx * i * 0.9f).toInt(), belowY, floor(player.posZ + dz * i * 0.9f).toInt())
			if (level.getBlockIdAt(pos) != air) continue
			val (face, neighbour) = faceFor(session, pos, air) ?: continue
			player.placeBlock(pos, face)
			player.swing(swing)
			if (rotate) {
				player.silentRotation = toRotation(player.vec3Position, neighbour.toVector3f().add(0.5f, 0.5f, 0.5f))
			}
			timer.reset()
			placed = true
			break
		}

		if (tower && angle == null && player.inputData.contains(PlayerAuthInputData.JUMP_DOWN) && (placed || player.onGround)) {
			session.netSession.inboundPacket(SetEntityMotionPacket().apply {
				runtimeEntityId = player.runtimeEntityId
				motion = Vector3f.from(0f, towerSpeed, 0f)
			})
		}
	}

	private fun faceFor(session: GameSession, pos: Vector3i, air: Int): Pair<EnumFacing, Vector3i>? {
		for (face in faceOrder) {
			val neighbour = pos.sub(face.unitVector)
			if (session.level.getBlockIdAt(neighbour) != air) return face to neighbour
		}
		return null
	}
}

/**
 * Both modes only change what the server is told, and whether a server accepts it depends on the server.
 * Clamp: limits the downward speed sent to the server once the player has fallen [minFall] blocks.
 * Glide: sends periodic glide start actions while falling.
 */
class ModuleNoFall : CheatModule("NoFall", CheatCategory.PLAYER) {

	private var mode by listValue("Mode", Mode.values(), Mode.CLAMP)
	private var minFall by floatValue("MinFall", 3f, 2f..10f)
	private var maxFallSpeed by floatValue("MaxFallSpeed", 0.15f, 0.05f..0.6f)

	private var fallen = 0f

	override fun onDisable() {
		fallen = 0f
	}

	private val onTick = handle<EventTick> {
		val player = session.player
		if (player.onGround) {
			fallen = 0f
		} else if (player.motionY < 0f) {
			fallen += -player.motionY
		}
		if (mode == Mode.GLIDE && fallen >= minFall && player.tickExists % 10 == 0L) {
			session.sendPacket(PlayerActionPacket().apply {
				runtimeEntityId = player.runtimeEntityId
				action = PlayerActionType.START_GLIDE
				blockPosition = Vector3i.ZERO
				resultPosition = Vector3i.ZERO
			})
		}
	}

	private val onOutbound = handle<EventPacketOutbound> {
		if (mode == Mode.CLAMP && packet is PlayerAuthInputPacket && fallen >= minFall && packet.delta.y < -maxFallSpeed) {
			packet.delta = Vector3f.from(packet.delta.x, -maxFallSpeed, packet.delta.z)
		}
	}

	private enum class Mode(override val choiceName: String) : NamedChoice {
		CLAMP("Clamp"), GLIDE("Glide")
	}
}

/**
 * Moves the player forward in small steps when a block is in the way. Whether the server accepts the
 * resulting position depends on the server.
 */
class ModulePhase : CheatModule("Phase", CheatCategory.PLAYER) {

	private var step by floatValue("Step", 0.35f, 0.1f..1f)
	private var delayMs by intValue("DelayMs", 50, 0..200)
	private var onlyWhenSneaking by boolValue("OnlyWhenSneaking", false)

	private val timer = MillisecondTimer()

	private val onTick = handle<EventTick> {
		val player = session.player
		val angle = player.moveDirectionAngle ?: return@handle
		if (onlyWhenSneaking && !player.isSneaking) return@handle
		if (!timer.hasTimePassed(delayMs)) return@handle

		val dx = -sin(angle)
		val dz = cos(angle)
		val probeX = floor(player.posX + dx * PROBE_DISTANCE).toInt()
		val probeZ = floor(player.posZ + dz * PROBE_DISTANCE).toInt()
		val feetY = floor(player.posY - PvpSupport.EYE_HEIGHT).toInt()
		val air = session.blockMapping.airId
		val blocked = session.level.getBlockIdAt(probeX, feetY, probeZ) != air ||
			session.level.getBlockIdAt(probeX, feetY + 1, probeZ) != air
		if (!blocked) return@handle

		player.teleport(player.posX + dx * step, player.posY, player.posZ + dz * step)
		timer.reset()
	}

	private companion object {
		const val PROBE_DISTANCE = 0.6f
	}
}
