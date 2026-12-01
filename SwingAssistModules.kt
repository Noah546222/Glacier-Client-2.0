// Derived work of ProtoHax (GPL-3.0). Keep this file under GPL-3.0.
package dev.sora.relay.cheat.module.impl.pvp

import dev.sora.relay.cheat.module.CheatCategory
import dev.sora.relay.cheat.module.CheatModule
import dev.sora.relay.game.GameSession
import dev.sora.relay.game.entity.EntityLocalPlayer
import dev.sora.relay.game.event.EventPacketOutbound
import dev.sora.relay.game.event.EventTick
import dev.sora.relay.game.utils.toRotation

/**
 * A relay cannot change the hit box the game uses locally, so HitBoxes and Reach work on missed swings:
 * when the client swings without hitting anything, the look ray is tested against grown hit boxes within
 * the configured reach, and an attack is sent for the target it finds.
 * The servers decides whether such a hit is accepted.
 */
internal object SwingAssist {

	/** Assumed reach when only HitBoxes is on. This is a guess, not a measured value. */
	const val BASE_REACH = 3.0f

	private const val SETTLE_MS = 60L
	private const val STALE_MS = 400L
	private const val CLIENT_ATTACK_WINDOW_MS = 120L

	fun process(session: GameSession, hitBoxes: ModuleHitBoxes, reach: ModuleReach) {
		val st = PvpSupport.state(session)
		val pending = st.pendingSwingMs
		if (pending == 0L) return
		val now = System.currentTimeMillis()
		if (now - pending < SETTLE_MS) return  // give a real attack time to arrive first
		st.pendingSwingMs = 0L
		if (now - pending > STALE_MS) return
		if (st.lastClientAttackMs >= pending - CLIENT_ATTACK_WINDOW_MS) return  // the client hit something itself

		val expand = if (hitBoxes.state) hitBoxes.size else 0f
		val maxReach = if (reach.state) reach.distance else BASE_REACH
		val mobs = (hitBoxes.state && hitBoxes.mobs) || (reach.state && reach.mobs)
		val hit = PvpSupport.rayTarget(session, maxReach, expand, mobs) ?: return

		val player = session.player
		player.silentRotation = toRotation(player.vec3Position, PvpSupport.center(hit.first))
		PvpSupport.selfSend(session) { player.attackEntity(hit.first, EntityLocalPlayer.SwingMode.NONE, false, false) }
	}
}

class ModuleHitBoxes : CheatModule("HitBoxes", CheatCategory.COMBAT) {

	private var sizeValue by floatValue("Size", 0.2f, 0.05f..1f)
	private var mobsValue by boolValue("AttackMobs", false)

	val size: Float get() = sizeValue
	val mobs: Boolean get() = mobsValue

	private val onOutbound = handle<EventPacketOutbound> { PvpSupport.noteClientInput(session, packet) }

	private val onTick = handle<EventTick> {
		SwingAssist.process(session, this@ModuleHitBoxes, moduleManager.getModule(ModuleReach::class.java))
	}
}

class ModuleReach : CheatModule("Reach", CheatCategory.COMBAT) {

	private var distanceValue by floatValue("Reach", 4f, 3f..6f)
	private var mobsValue by boolValue("AttackMobs", false)

	val distance: Float get() = distanceValue
	val mobs: Boolean get() = mobsValue

	private val onOutbound = handle<EventPacketOutbound> { PvpSupport.noteClientInput(session, packet) }

	private val onTick = handle<EventTick> {
		SwingAssist.process(session, moduleManager.getModule(ModuleHitBoxes::class.java), this@ModuleReach)
	}
}
