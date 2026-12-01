// Derived work of ProtoHax (GPL-3.0). Keep this file under GPL-3.0.
package dev.sora.relay.cheat.module.impl.pvp

import dev.sora.relay.cheat.module.CheatCategory
import dev.sora.relay.cheat.module.CheatModule
import dev.sora.relay.cheat.value.NamedChoice
import dev.sora.relay.game.entity.EntityLocalPlayer
import dev.sora.relay.game.event.EventPacketInbound
import dev.sora.relay.game.event.EventPacketOutbound
import dev.sora.relay.game.event.EventTick
import dev.sora.relay.game.utils.Rotation
import dev.sora.relay.game.utils.getAngleDifference
import dev.sora.relay.game.utils.getRotationDifference
import dev.sora.relay.game.utils.toRotation
import org.cloudburstmc.math.vector.Vector3f
import org.cloudburstmc.protocol.bedrock.packet.SetEntityMotionPacket
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

class ModuleKillAura : CheatModule("KillAura", CheatCategory.COMBAT) {

	private val cps = clickValue("CPS", 8..12, 1..20)
	private var range by floatValue("Range", 3.5f, 2f..7f)
	private var fov by floatValue("FOV", 360f, 30f..360f)
	private var priority by listValue("Priority", Priority.values(), Priority.DISTANCE)
	private var attackMobs by boolValue("AttackMobs", false)
	private var rotation by listValue("Rotation", RotationMode.values(), RotationMode.SILENT)
	private var swing by listValue("SwordAnimation", EntityLocalPlayer.SwingMode.values(), EntityLocalPlayer.SwingMode.BOTH)
	private var swingSound by boolValue("SwingSound", true)
	private var showTarget by boolValue("ShowTarget", true)
	private var ringParticle by listValue("RingParticle", ParticlePreset.values(), ParticlePreset.END_ROD)
	private var ringStyle by listValue("RingStyle", RingStyle.values(), RingStyle.WAVE)
	private var ringRadius by floatValue("RingRadius", 0.8f, 0.3f..2f)
	private var ringPoints by intValue("RingPoints", 14, 6..32)

	private var tickCounter = 0

	private val onTick = handle<EventTick> {
		val player = session.player
		val st = PvpSupport.state(session)
		val eye = player.vec3Position
		val current = Rotation(player.rotationYaw, player.rotationPitch)

		val inView = PvpSupport.candidates(session, range, attackMobs).filter {
			fov >= 360f || abs(getAngleDifference(toRotation(eye, PvpSupport.center(it)).yaw, current.yaw)) <= fov / 2f
		}
		if (inView.isEmpty()) return@handle

		val target = when (priority) {
			Priority.DISTANCE -> inView.minBy { PvpSupport.distanceToBox(eye, PvpSupport.boxOf(it, 0f)) }
			Priority.HEALTH -> inView.minBy { PvpSupport.health(it) }
			Priority.ANGLE -> inView.minBy { getRotationDifference(current, toRotation(eye, PvpSupport.center(it))) }
		}
		st.setTarget(target)

		if (cps.canClick) {
			PvpSupport.selfSend(session) { player.attackEntity(target, swing, swingSound, false) }
			cps.click()
		}
		if (rotation == RotationMode.SILENT) {
			player.silentRotation = toRotation(eye, PvpSupport.center(target))
		}

		if (showTarget && ++tickCounter % 2 == 0) {
			val feet = PvpSupport.feetPos(target)
			val t = System.currentTimeMillis()
			val height = when (ringStyle) {
				RingStyle.FEET -> 0.05f
				RingStyle.WAVE -> 0.1f + 1.6f * (0.5f + 0.5f * sin(t / 350.0).toFloat())
			}
			PvpSupport.ring(session, Vector3f.from(feet.x, feet.y + height, feet.z), ringRadius, ringPoints,
				ringParticle.identifier, (t / 600.0).toFloat())
		}
	}

	private enum class Priority(override val choiceName: String) : NamedChoice {
		DISTANCE("Distance"), HEALTH("Health"), ANGLE("Angle")
	}

	private enum class RotationMode(override val choiceName: String) : NamedChoice {
		SILENT("Silent"), NONE("None")
	}

	private enum class RingStyle(override val choiceName: String) : NamedChoice {
		FEET("Feet"), WAVE("Wave")
	}
}

class ModuleAutoClicker : CheatModule("AutoClicker", CheatCategory.COMBAT) {

	private val cps = clickValue("CPS", 8..12, 1..20)
	private var reach by floatValue("Reach", 3f, 2f..6f)
	private var requireInput by boolValue("RequireInput", true)
	private var holdWindow by intValue("HoldWindowMs", 350, 100..1500)
	private var attackMobs by boolValue("AttackMobs", false)
	private var swing by listValue("Swing", EntityLocalPlayer.SwingMode.values(), EntityLocalPlayer.SwingMode.BOTH)
	private var swingSound by boolValue("SwingSound", true)

	private val onOutbound = handle<EventPacketOutbound> { PvpSupport.noteClientInput(session, packet) }

	private val onTick = handle<EventTick> {
		val st = PvpSupport.state(session)
		if (requireInput && System.currentTimeMillis() - st.lastInputMs > holdWindow) return@handle
		if (!cps.canClick) return@handle
		val hit = PvpSupport.rayTarget(session, reach, 0f, attackMobs) ?: return@handle
		PvpSupport.selfSend(session) { session.player.attackEntity(hit.first, swing, swingSound, false) }
		cps.click()
	}
}

/**
 * Nudges the rotation the server sees toward the closest target in view.
 * The camera on the device is not moved: this is a server-side rotation only.
 */
class ModuleAimAssist : CheatModule("AimAssist", CheatCategory.COMBAT) {

	private var range by floatValue("Range", 5f, 2f..8f)
	private var fov by floatValue("FOV", 70f, 10f..180f)
	private var strength by floatValue("Strength", 0.25f, 0.05f..1f)
	private var vertical by boolValue("Vertical", true)
	private var onlyWhileAttacking by boolValue("OnlyWhileAttacking", true)
	private var holdWindow by intValue("HoldWindowMs", 300, 100..1500)
	private var attackMobs by boolValue("AttackMobs", false)

	private val onOutbound = handle<EventPacketOutbound> { PvpSupport.noteClientInput(session, packet) }

	private val onTick = handle<EventTick> {
		val player = session.player
		val st = PvpSupport.state(session)
		if (onlyWhileAttacking && System.currentTimeMillis() - st.lastInputMs > holdWindow) return@handle

		val eye = player.vec3Position
		val current = Rotation(player.rotationYaw, player.rotationPitch)
		val best = PvpSupport.candidates(session, range, attackMobs)
			.map { it to toRotation(eye, PvpSupport.center(it)) }
			.filter { abs(getAngleDifference(it.second.yaw, current.yaw)) <= fov / 2f }
			.minByOrNull { getRotationDifference(current, it.second) } ?: return@handle

		val desired = best.second
		val yaw = current.yaw + getAngleDifference(desired.yaw, current.yaw) * strength
		val pitch = if (vertical) current.pitch + (desired.pitch - current.pitch) * strength else current.pitch
		player.silentRotation = Rotation(yaw, pitch)
	}
}

/**
 * Circles around the target by pushing the client's own motion.
 * If it circles the wrong way for your setup, flip FlipDirection.
 */
class ModuleTargetStrafe : CheatModule("TargetStrafe", CheatCategory.COMBAT) {

	private var speed by floatValue("Speed", 0.28f, 0.1f..1.5f)
	private var radius by floatValue("Radius", 2.5f, 1f..6f)
	private var activation by floatValue("Range", 6f, 2f..10f)
	private var flipDirection by boolValue("FlipDirection", false)
	private var autoFlip by boolValue("AutoFlip", true)
	private var onlyWithKillAura by boolValue("OnlyWithKillAura", true)
	private var targetMobs by boolValue("TargetMobs", false)
	private var onlyWhileMoving by boolValue("OnlyWhileMoving", true)

	private var blockedTicks = 0
	private var direction = 1f

	override fun onDisable() {
		blockedTicks = 0
		direction = 1f
	}

	private val onTick = handle<EventTick> {
		val player = session.player
		val st = PvpSupport.state(session)
		val target = st.currentTarget()
			?: if (onlyWithKillAura) null else PvpSupport.candidates(session, activation, targetMobs)
				.minByOrNull { PvpSupport.distanceToBox(player.vec3Position, PvpSupport.boxOf(it, 0f)) }
		if (target == null) return@handle
		if (onlyWhileMoving && player.moveDirectionAngle == null) return@handle

		val feet = PvpSupport.feetPos(target)
		val dx = player.posX - feet.x
		val dz = player.posZ - feet.z
		val dist = hypot(dx, dz)
		if (dist < 0.01f || dist > activation) return@handle

		val moved = hypot(player.posX - player.prevPosX, player.posZ - player.prevPosZ)
		if (autoFlip && moved < speed * 0.2f) {
			if (++blockedTicks >= 6) {
				direction = -direction
				blockedTicks = 0
			}
		} else {
			blockedTicks = 0
		}

		val side = (if (flipDirection) -1f else 1f) * direction
		val rx = dx / dist
		val rz = dz / dist
		val push = max(-speed, min(speed, (radius - dist) * 0.6f))
		var vx = -rz * side * speed + rx * push
		var vz = rx * side * speed + rz * push
		val len = hypot(vx, vz)
		if (len > speed) {
			vx *= speed / len
			vz *= speed / len
		}
		session.netSession.inboundPacket(SetEntityMotionPacket().apply {
			runtimeEntityId = player.runtimeEntityId
			motion = Vector3f.from(vx, player.motionY, vz)
		})
	}
}

class ModuleVelocity : CheatModule("Velocity", CheatCategory.COMBAT) {

	/** Percent of the server's knockback that is kept. */
	private var horizontal by floatValue("Horizontal", 0f, 0f..100f)
	private var vertical by floatValue("Vertical", 100f, 0f..100f)
	private var chance by floatValue("Chance", 100f, 0f..100f)

	private val onInbound = handle<EventPacketInbound> {
		val p = packet
		if (p !is SetEntityMotionPacket || p.runtimeEntityId != session.player.runtimeEntityId) return@handle
		if (Math.random() * 100.0 > chance) return@handle
		if (horizontal <= 0f && vertical <= 0f) {
			cancel()
			return@handle
		}
		p.motion = Vector3f.from(p.motion.x * horizontal / 100f, p.motion.y * vertical / 100f, p.motion.z * horizontal / 100f)
	}
}
