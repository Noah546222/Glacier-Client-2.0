// Derived work of ProtoHax (GPL-3.0). Keep this file under GPL-3.0.
package dev.sora.relay.cheat.module.impl.pvp

import dev.sora.relay.cheat.module.CheatCategory
import dev.sora.relay.cheat.module.CheatModule
import dev.sora.relay.cheat.value.NamedChoice
import dev.sora.relay.game.event.EventPacketInbound
import dev.sora.relay.game.event.EventPacketOutbound
import dev.sora.relay.game.event.EventTick
import dev.sora.relay.game.utils.getAngleDifference
import org.cloudburstmc.math.vector.Vector3f
import org.cloudburstmc.protocol.bedrock.data.Ability
import org.cloudburstmc.protocol.bedrock.data.AbilityLayer
import org.cloudburstmc.protocol.bedrock.data.PlayerAuthInputData
import org.cloudburstmc.protocol.bedrock.data.PlayerPermission
import org.cloudburstmc.protocol.bedrock.data.command.CommandPermission
import org.cloudburstmc.protocol.bedrock.packet.RequestAbilityPacket
import org.cloudburstmc.protocol.bedrock.packet.SetEntityMotionPacket
import org.cloudburstmc.protocol.bedrock.packet.StartGamePacket
import org.cloudburstmc.protocol.bedrock.packet.UpdateAbilitiesPacket
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

private fun dev.sora.relay.game.GameSession.pushMotion(x: Float, y: Float, z: Float) {
	netSession.inboundPacket(SetEntityMotionPacket().apply {
		runtimeEntityId = player.runtimeEntityId
		motion = Vector3f.from(x, y, z)
	})
}

class ModuleFly : CheatModule("Fly", CheatCategory.MOVEMENT) {

	private var mode by listValue("Mode", Mode.values(), Mode.MOTION)
	/** Motion mode, blocks per tick. */
	private var speed by floatValue("Speed", 0.5f, 0.1f..3f)
	private var verticalSpeed by floatValue("VerticalSpeed", 0.5f, 0.1f..2f)
	/** Abilities mode: the fly speed value the client uses. */
	private var abilitySpeed by floatValue("AbilitySpeed", 0.1f, 0.05f..0.5f)

	private fun abilityPacket(enabled: Boolean) = UpdateAbilitiesPacket().apply {
		uniqueEntityId = session.player.uniqueEntityId
		playerPermission = PlayerPermission.OPERATOR
		commandPermission = CommandPermission.OWNER
		abilityLayers.add(AbilityLayer().apply {
			layerType = AbilityLayer.Type.BASE
			abilitiesSet.addAll(Ability.values())
			abilityValues.addAll(listOf(Ability.BUILD, Ability.MINE, Ability.DOORS_AND_SWITCHES, Ability.OPEN_CONTAINERS,
				Ability.ATTACK_PLAYERS, Ability.ATTACK_MOBS, Ability.OPERATOR_COMMANDS, Ability.FLY_SPEED, Ability.WALK_SPEED))
			if (enabled) abilityValues.add(Ability.MAY_FLY)
			walkSpeed = 0.1f
			flySpeed = if (enabled) abilitySpeed else 0.05f
		})
	}

	override fun onEnable() {
		if (mode == Mode.ABILITIES && session.netSessionInitialized) session.netSession.inboundPacket(abilityPacket(true))
	}

	override fun onDisable() {
		if (mode == Mode.ABILITIES && session.netSessionInitialized) session.netSession.inboundPacket(abilityPacket(false))
	}

	private val onTick = handle<EventTick> {
		val player = session.player
		if (mode == Mode.ABILITIES) {
			if (player.tickExists % 10 == 0L) session.netSession.inboundPacket(abilityPacket(true))
			return@handle
		}
		val angle = player.moveDirectionAngle
		val vy = when {
			player.inputData.contains(PlayerAuthInputData.JUMP_DOWN) -> verticalSpeed
			player.isSneaking -> -verticalSpeed
			else -> 0f
		}
		session.pushMotion(
			if (angle != null) -sin(angle) * speed else 0f,
			vy,
			if (angle != null) cos(angle) * speed else 0f
		)
	}

	private val onInbound = handle<EventPacketInbound> {
		if (mode != Mode.ABILITIES) return@handle
		if (packet is UpdateAbilitiesPacket) {
			cancel()
			session.netSession.inboundPacket(abilityPacket(true))
		} else if (packet is StartGamePacket) {
			session.netSession.inboundPacket(abilityPacket(true))
		}
	}

	// Keeps the server from learning that the client toggled flying.
	private val onOutbound = handle<EventPacketOutbound> {
		if (mode == Mode.ABILITIES && packet is RequestAbilityPacket && packet.ability == Ability.FLYING) cancel()
	}

	private enum class Mode(override val choiceName: String) : NamedChoice {
		MOTION("Motion"), ABILITIES("Abilities")
	}
}

class ModuleAirJump : CheatModule("AirJump", CheatCategory.MOVEMENT) {

	private var jumpHeight by floatValue("JumpHeight", 0.42f, 0.2f..1f)
	private var speedMultiplier by floatValue("SpeedMultiplier", 1f, 0.5f..3f)
	private var delayMs by intValue("DelayMs", 150, 0..500)
	/** 0 means unlimited. */
	private var maxJumps by intValue("MaxJumps", 0, 0..10)

	private var jumpHeld = false
	private var used = 0
	private var lastJump = 0L

	override fun onDisable() {
		jumpHeld = false
		used = 0
	}

	private val onTick = handle<EventTick> {
		val player = session.player
		val down = player.inputData.contains(PlayerAuthInputData.JUMP_DOWN)
		val pressed = down && !jumpHeld
		jumpHeld = down
		if (player.onGround) used = 0
		if (!pressed || player.onGround || player.prevOnGround) return@handle
		if (maxJumps > 0 && used >= maxJumps) return@handle
		val now = System.currentTimeMillis()
		if (now - lastJump < delayMs) return@handle
		lastJump = now
		used++
		session.pushMotion(player.motionX * speedMultiplier, jumpHeight, player.motionZ * speedMultiplier)
	}
}

class ModuleSpeed : CheatModule("Speed", CheatCategory.MOVEMENT) {

	/** Blocks per tick. */
	private var speed by floatValue("Speed", 0.4f, 0.1f..2f)
	private var onlyOnGround by boolValue("OnlyOnGround", false)
	private var autoJump by boolValue("AutoJump", false)
	private var jumpHeight by floatValue("JumpHeight", 0.42f, 0.2f..1f)

	private val onTick = handle<EventTick> {
		val player = session.player
		val angle = player.moveDirectionAngle ?: return@handle
		if (onlyOnGround && !player.onGround) return@handle
		val vy = if (autoJump && player.onGround) jumpHeight else player.motionY
		session.pushMotion(-sin(angle) * speed, vy, cos(angle) * speed)
	}
}

class ModuleAutoSprint : CheatModule("AutoSprint", CheatCategory.MOVEMENT) {

	private var omni by boolValue("Omni", false)
	private var whileSneaking by boolValue("WhileSneaking", false)

	private val onTick = handle<EventTick> {
		val player = session.player
		val angle = player.moveDirectionAngle
		val forward = angle != null &&
			(omni || abs(getAngleDifference(Math.toDegrees(angle.toDouble()).toFloat(), player.rotationYaw)) < 80f)
		if (!forward || (player.isSneaking && !whileSneaking)) return@handle

		val input = player.inputData
		if (!player.isSprinting && !input.contains(PlayerAuthInputData.START_SPRINTING)) input.add(PlayerAuthInputData.START_SPRINTING)
		if (!input.contains(PlayerAuthInputData.SPRINT_DOWN)) input.add(PlayerAuthInputData.SPRINT_DOWN)
		if (!input.contains(PlayerAuthInputData.SPRINTING)) input.add(PlayerAuthInputData.SPRINTING)
	}
}
