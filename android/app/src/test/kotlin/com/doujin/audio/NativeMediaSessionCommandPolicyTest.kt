package com.doujin.audio

import androidx.media3.common.Player
import com.doujin.audio.player.session.MediaSessionPlayer
import java.lang.reflect.Proxy
import org.junit.Assert.assertEquals
import org.junit.Test

class NativeMediaSessionCommandPolicyTest {
    @Test
    fun `media session delegates explicit play and pause requests to native playback commands`() {
        val requests = mutableListOf<Boolean>()
        val delegate = Proxy.newProxyInstance(
            Player::class.java.classLoader,
            arrayOf(Player::class.java)
        ) { _, method, _ -> error("Unexpected direct player call: ${method.name}") } as Player
        val player = MediaSessionPlayer(delegate, onSetPlayWhenReady = { requests.add(it) })

        player.play()
        player.play()
        player.pause()
        player.playWhenReady = false

        assertEquals(listOf(true, true, false, false), requests)
    }
}
