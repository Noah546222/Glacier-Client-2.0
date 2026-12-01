// Derived work of ProtoHax (GPL-3.0). Keep this file under GPL-3.0.
package dev.sora.relay.cheat.module.impl.pvp

import dev.sora.relay.cheat.value.NamedChoice
import dev.sora.relay.game.GameSession
import dev.sora.relay.game.entity.Entity
import dev.sora.relay.game.entity.EntityItem
import dev.sora.relay.game.entity.EntityLocalPlayer
import dev.sora.relay.game.entity.EntityPlayer
import dev.sora.relay.game.entity.EntityUnknown
import dev.sora.relay.game.utils.AxisAlignedBB
import dev.sora.relay.game.utils.constants.Attribute
import org.cloudburstmc.math.vector.Vector3f
import org.cloudburstmc.protocol.bedrock.data.inventory.ContainerType
import org.cloudburstmc.protocol.bedrock.data.inventory.transaction.InventoryTransactionType
import org.cloudburstmc.protocol.bedrock.packet.AnimatePacket
import org.cloudburstmc.protocol.bedrock.packet.BedrockPacket
import org.cloudburstmc.protocol.bedrock.packet.ContainerClosePacket
import org.cloudburstmc.protocol.bedrock.packet.InventoryTransactionPacket
import org.cloudburstmc.protocol.bedrock.packet.SpawnParticleEffectPacket
import java.util.Optional
import java.util.WeakHashMap
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** Mutable per-session combat state shared between PvP modules. */
class PvpState {
	@Volatile var target: Entity? = null
	@Volatile var targetSeenMs = 0L
	@Volatile var lastInputMs = 0L
	@Volatile var lastClientAttackMs = 0L
	@Volatile var pendingSwingMs = 0L
	@Volatile var selfSending = false

	fun setTarget(entity: Entity?) {
		target = entity
		if (entity != null) targetSeenMs = System.currentTimeMillis()
	}

	/** The KillAura target, held for a short moment after it was last seen. */
	fun currentTarget(): Entity? =
		target?.takeIf { System.currentTimeMillis() - targetSeenMs < TARGET_HOLD_MS }

	private companion object {
		const val TARGET_HOLD_MS = 400L
	}
}

/**
 * Particle names are taken from my memory of the vanilla resource pack and are NOT verified on 26.62.
 * A wrong name only means that preset draws nothing.
 */
enum class ParticlePreset(override val choiceName: String, val identifier: String) : NamedChoice {
	END_ROD("EndRod", "minecraft:endrod"),
	FLAME("Flame", "minecraft:basic_flame_particle"),
	BLUE_FLAME("BlueFlame", "minecraft:blue_flame_particle"),
	VILLAGER("Villager", "minecraft:villager_happy"),
	TOTEM("Totem", "minecraft:totem_particle"),
	SPARK("Spark", "minecraft:electric_spark_particle"),
	HEART("Heart", "minecraft:heart_particle")
}

object PvpSupport {

	// Vanilla player size. Other mobs use the same box, so mob hit tests are approximate.
	const val BOX_WIDTH = 0.6f
	const val BOX_HEIGHT = 1.8f
	const val EYE_HEIGHT = 1.62f

	private val states = WeakHashMap<GameSession, PvpState>()

	fun state(session: GameSession): PvpState = synchronized(states) { states.getOrPut(session) { PvpState() } }

	/** Runs [block] while marking packets as sent by us, so input tracking ignores them. */
	fun <T> selfSend(session: GameSession, block: () -> T): T {
		val st = state(session)
		st.selfSending = true
		try {
			return block()
		} finally {
			st.selfSending = false
		}
	}

	fun noteClientInput(session: GameSession, packet: BedrockPacket) {
		val st = state(session)
		if (st.selfSending) return
		val now = System.currentTimeMillis()
		if (packet is InventoryTransactionPacket && packet.transactionType == InventoryTransactionType.ITEM_USE_ON_ENTITY
			&& packet.actionType == 1) {
			st.lastClientAttackMs = now
			st.lastInputMs = now
		} else if (packet is AnimatePacket && packet.action == AnimatePacket.Action.SWING_ARM) {
			st.lastInputMs = now
			st.pendingSwingMs = now
		}
	}

	// ---- entities

	fun entities(session: GameSession): List<Entity> {
		repeat(3) {
			try {
				return session.level.entityMap.values.toList()
			} catch (e: ConcurrentModificationException) {
				// the network thread changed the map while copying, retry
			}
		}
		return emptyList()
	}

	// Heuristic deny list for non-living entities spawned through AddEntity.
	private val nonTargets = setOf(
		"minecraft:item", "minecraft:xp_orb", "minecraft:arrow", "minecraft:armor_stand", "minecraft:thrown_trident",
		"minecraft:snowball", "minecraft:egg", "minecraft:ender_pearl", "minecraft:fishing_hook", "minecraft:lightning_bolt",
		"minecraft:area_effect_cloud", "minecraft:falling_block", "minecraft:tnt", "minecraft:boat", "minecraft:chest_boat",
		"minecraft:minecart", "minecraft:xp_bottle", "minecraft:splash_potion", "minecraft:fireball", "minecraft:small_fireball",
		"minecraft:wither_skull", "minecraft:firework_rocket", "minecraft:ender_crystal", "minecraft:painting"
	)

	fun isCandidate(session: GameSession, entity: Entity, includeMobs: Boolean): Boolean {
		if (entity === session.player || entity is EntityLocalPlayer) return false
		return when (entity) {
			is EntityPlayer -> true
			is EntityItem -> false
			is EntityUnknown -> includeMobs && entity.identifier !in nonTargets
			else -> false
		}
	}

	fun feetPos(entity: Entity): Vector3f =
		if (entity is EntityPlayer) entity.vec3PositionFeet else entity.vec3Position

	fun center(entity: Entity): Vector3f = feetPos(entity).add(0f, BOX_HEIGHT * 0.5f, 0f)

	fun boxOf(entity: Entity, expand: Float): AxisAlignedBB {
		val f = feetPos(entity)
		val hw = BOX_WIDTH / 2f + expand
		return AxisAlignedBB(f.x - hw, f.y - expand, f.z - hw, f.x + hw, f.y + BOX_HEIGHT + expand, f.z + hw)
	}

	fun distanceToBox(point: Vector3f, box: AxisAlignedBB): Float {
		val dx = max(max(box.minX - point.x, 0f), point.x - box.maxX)
		val dy = max(max(box.minY - point.y, 0f), point.y - box.maxY)
		val dz = max(max(box.minZ - point.z, 0f), point.z - box.maxZ)
		return sqrt(dx * dx + dy * dy + dz * dz)
	}

	fun candidates(session: GameSession, maxDistance: Float, includeMobs: Boolean): List<Entity> {
		val eye = session.player.vec3Position
		return entities(session).filter {
			isCandidate(session, it, includeMobs) && distanceToBox(eye, boxOf(it, 0f)) <= maxDistance
		}
	}

	fun health(entity: Entity): Float = entity.attributes[Attribute.HEALTH]?.value ?: Float.MAX_VALUE

	// ---- rays (Bedrock: yaw 0 looks along +z, positive pitch looks down)

	fun lookDirection(yawDeg: Float, pitchDeg: Float): Vector3f {
		val yaw = Math.toRadians(yawDeg.toDouble())
		val pitch = Math.toRadians(pitchDeg.toDouble())
		return Vector3f.from(
			(-sin(yaw) * cos(pitch)).toFloat(),
			(-sin(pitch)).toFloat(),
			(cos(yaw) * cos(pitch)).toFloat()
		)
	}

	/** Distance along the ray at which it enters [box], or null when it misses. */
	fun rayDistance(origin: Vector3f, dir: Vector3f, box: AxisAlignedBB): Float? {
		val o = floatArrayOf(origin.x, origin.y, origin.z)
		val d = floatArrayOf(dir.x, dir.y, dir.z)
		val lo = floatArrayOf(box.minX, box.minY, box.minZ)
		val hi = floatArrayOf(box.maxX, box.maxY, box.maxZ)
		var tMin = 0f
		var tMax = Float.MAX_VALUE
		for (i in 0..2) {
			if (abs(d[i]) < 1e-6f) {
				if (o[i] < lo[i] || o[i] > hi[i]) return null
			} else {
				var t1 = (lo[i] - o[i]) / d[i]
				var t2 = (hi[i] - o[i]) / d[i]
				if (t1 > t2) { val s = t1; t1 = t2; t2 = s }
				tMin = max(tMin, t1)
				tMax = min(tMax, t2)
				if (tMin > tMax) return null
			}
		}
		return tMin
	}

	/** The closest candidate hit by the player's look ray within [reach], using hit boxes grown by [expand]. */
	fun rayTarget(session: GameSession, reach: Float, expand: Float, includeMobs: Boolean): Pair<Entity, Float>? {
		val player = session.player
		val eye = player.vec3Position
		val dir = lookDirection(player.rotationYaw, player.rotationPitch)
		var best: Pair<Entity, Float>? = null
		for (e in candidates(session, reach + expand + 1f, includeMobs)) {
			val d = rayDistance(eye, dir, boxOf(e, expand)) ?: continue
			if (d <= reach && (best == null || d < best.second)) best = e to d
		}
		return best
	}

	// ---- client-side visuals

	fun spawnParticle(session: GameSession, identifier: String, position: Vector3f) {
		session.netSession.inboundPacket(SpawnParticleEffectPacket().apply {
			dimensionId = session.level.dimension
			uniqueEntityId = -1
			this.position = position
			this.identifier = identifier
			molangVariablesJson = Optional.empty()  // PROTOCOL-DEPENDENT: remove if the codec has no such field
		})
	}

	fun ring(session: GameSession, centre: Vector3f, radius: Float, points: Int, identifier: String, phase: Float) {
		for (i in 0 until points) {
			val a = phase + (Math.PI * 2.0 * i / points).toFloat()
			spawnParticle(session, identifier, Vector3f.from(centre.x + cos(a) * radius, centre.y, centre.z + sin(a) * radius))
		}
	}

	// ---- containers

	/** PROTOCOL-DEPENDENT: codecs from protocol 685 on also need `type` set on this packet. */
	fun closeContainer(session: GameSession, containerId: Int) {
		val packet = ContainerClosePacket().apply {
			id = containerId.toByte()
			serverInitiated = false
		}
		session.netSession.outboundPacket(packet)
		session.sendPacketToClient(packet)
	}

	@Suppress("unused")
	val chestTypes = setOf(ContainerType.CONTAINER)
}
