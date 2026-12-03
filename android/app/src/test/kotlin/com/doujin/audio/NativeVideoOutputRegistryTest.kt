package com.doujin.audio

import com.doujin.audio.player.video.NativeVideoOutputBinding
import com.doujin.audio.player.video.NativeVideoOutputRegistry

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeVideoOutputRegistryTest {
    @Test
    fun `releasing a decoder detaches it and a later player can rebind the same page`() {
        var player: FakePlayer? = FakePlayer(playing = true)
        val output = FakeOutput()
        val registry = NativeVideoOutputRegistry<FakePlayer>({ player }, FakePlayer::playing)
        registry.register("session", "owner", output)
        assertTrue(registry.hasOutput("session"))
        registry.detachPlayer("session")
        assertTrue(registry.hasOutput("session"))
        assertNull(output.player)
        assertFalse(output.screenKeptOn)
        player = null
        registry.refresh("session", "owner")
        assertNull(output.player)
        player = FakePlayer(playing = true)
        registry.refresh("session", "owner")
        assertSame(player, output.player)
        assertTrue(output.screenKeptOn)
    }
    @Test
    fun `register binds the current player and refresh follows replacement`() {
        val firstPlayer = FakePlayer(playing = true)
        val secondPlayer = FakePlayer(playing = false)
        var player: FakePlayer? = firstPlayer
        val output = FakeOutput()
        val registry = NativeVideoOutputRegistry<FakePlayer>(
            playerForSession = { player },
            shouldKeepScreenOn = FakePlayer::playing
        )

        registry.register("session", "owner", output)

        assertSame(firstPlayer, output.player)
        assertTrue(output.screenKeptOn)

        player = secondPlayer
        assertTrue(registry.refresh("session", "owner"))
        assertSame(secondPlayer, output.player)
        assertFalse(output.screenKeptOn)
    }

    @Test
    fun `new owner detaches old output and stale refresh cannot reclaim it`() {
        val player = FakePlayer(playing = true)
        val newOutput = FakeOutput()
        val oldOutput = FakeOutput { next ->
            if (next == null) assertSame(player, newOutput.player)
        }
        val registry = NativeVideoOutputRegistry<FakePlayer>(
            playerForSession = { player },
            shouldKeepScreenOn = FakePlayer::playing
        )

        registry.register("session", "inline", oldOutput)
        registry.register("session", "fullscreen", newOutput)

        assertNull(oldOutput.player)
        assertFalse(oldOutput.screenKeptOn)
        assertSame(player, newOutput.player)
        assertFalse(registry.refresh("session", "inline"))
        assertSame(player, newOutput.player)
    }

    @Test
    fun `stale unregister leaves active output attached`() {
        val player = FakePlayer(playing = true)
        val oldOutput = FakeOutput()
        val newOutput = FakeOutput()
        val registry = NativeVideoOutputRegistry<FakePlayer>(
            playerForSession = { player },
            shouldKeepScreenOn = FakePlayer::playing
        )

        registry.register("session", "inline", oldOutput)
        registry.register("session", "fullscreen", newOutput)
        registry.unregister("session", "inline")

        assertTrue(registry.hasOutput("session"))
        assertSame(player, newOutput.player)
        assertEquals(1, newOutput.boundPlayers.size)

        registry.unregister("session", "fullscreen")
        assertFalse(registry.hasOutput("session"))
        assertNull(newOutput.player)
        assertFalse(newOutput.screenKeptOn)
    }

    @Test
    fun `refresh and pause keep the same player bound while updating screen state`() {
        val player = FakePlayer(playing = true)
        val output = FakeOutput()
        val registry = NativeVideoOutputRegistry<FakePlayer>(
            playerForSession = { player },
            shouldKeepScreenOn = FakePlayer::playing
        )

        registry.register("session", "owner", output)

        assertTrue(registry.refresh("session", "owner"))
        assertEquals(listOf(player), output.boundPlayers)
        assertSame(player, output.player)
        assertTrue(output.screenKeptOn)

        player.playing = false
        assertTrue(registry.refresh("session", "owner"))
        assertEquals(listOf(player), output.boundPlayers)
        assertSame(player, output.player)
        assertFalse(output.screenKeptOn)
    }

    @Test
    fun `refreshSession rebinds rebuilt player without requiring owner id`() {
        var player: FakePlayer? = FakePlayer(playing = true)
        val output = FakeOutput()
        val registry = NativeVideoOutputRegistry<FakePlayer>(
            playerForSession = { player },
            shouldKeepScreenOn = FakePlayer::playing
        )

        registry.register("session", "owner", output)
        registry.detachPlayer("session")
        assertNull(output.player)

        val rebuilt = FakePlayer(playing = true)
        player = rebuilt
        assertTrue(registry.refreshSession("session"))
        assertSame(rebuilt, output.player)
        assertTrue(output.screenKeptOn)
        assertFalse(registry.refreshSession("unknown"))
    }

    @Test
    fun `retired player cleanup does not detach a replacement player`() {
        val original = FakePlayer(playing = true)
        var player = original
        val output = FakeOutput()
        val registry = NativeVideoOutputRegistry<FakePlayer>({ player }, FakePlayer::playing)
        registry.register("session", "owner", output)

        val replacement = FakePlayer(playing = true)
        player = replacement
        registry.refreshSession("session")
        registry.detachPlayer("session", original)

        assertSame(replacement, output.player)
        assertTrue(output.screenKeptOn)
    }

    @Test
    fun `screen off or hidden window detaches surface while retaining registration and rebinds when visible`() {
        val player = FakePlayer(playing = true)
        val output = FakeOutput()
        val registry = NativeVideoOutputRegistry<FakePlayer>(
            playerForSession = { player },
            shouldKeepScreenOn = FakePlayer::playing
        )

        registry.register("session", "owner", output)
        assertSame(player, output.player)
        assertTrue(output.screenKeptOn)

        registry.setScreenInteractive(false)
        assertTrue(registry.hasOutput("session"))
        assertNull(output.player)
        assertFalse(output.screenKeptOn)

        output.isViewVisible = false
        registry.setScreenInteractive(true)
        assertTrue(registry.hasOutput("session"))
        assertNull(output.player)
        assertFalse(output.screenKeptOn)

        output.isViewVisible = true
        assertTrue(registry.refresh("session", "owner"))
        assertSame(player, output.player)
        assertTrue(output.screenKeptOn)
    }
}

private data class FakePlayer(var playing: Boolean)

private class FakeOutput(
    private val onBind: (FakePlayer?) -> Unit = {}
) : NativeVideoOutputBinding<FakePlayer> {
    override var isViewVisible: Boolean = true
    var player: FakePlayer? = null
    var screenKeptOn: Boolean = false
    val boundPlayers = mutableListOf<FakePlayer?>()

    override fun bindPlayer(player: FakePlayer?) {
        this.player = player
        boundPlayers += player
        onBind(player)
    }

    override fun setKeepScreenOn(keepScreenOn: Boolean) {
        screenKeptOn = keepScreenOn
    }
}
