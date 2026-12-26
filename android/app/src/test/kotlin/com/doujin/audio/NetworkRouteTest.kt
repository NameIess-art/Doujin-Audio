package com.doujin.audio

import com.doujin.audio.common.network.Socks5SocketFactory
import com.doujin.audio.common.network.NetworkRouteDns
import com.doujin.audio.common.network.NetworkRoute
import com.doujin.audio.common.network.NetworkRouteRuntime
import com.doujin.audio.common.network.createClient
import com.doujin.audio.common.network.isLocalOrPrivateHost
import org.junit.Assert.*
import org.junit.Test
import java.net.ServerSocket
import java.net.DatagramSocket
import java.net.DatagramPacket
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Request
import java.net.InetAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.URI
import java.net.SocketAddress
import java.net.InetSocketAddress
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class NetworkRouteTest {
    @Test
    fun systemProxyFallbackAndRedirectPolicyKeepTargetDnsSeparate() {
        ServerSocket(0).use { server ->
            val deadPort = ServerSocket(0).use { it.localPort }
            val selected = mutableListOf<String>()
            val failed = mutableListOf<SocketAddress>()
            val resolved = mutableListOf<String>()
            val selector = object : ProxySelector() {
                override fun select(uri: URI): List<Proxy> {
                    selected += uri.host
                    return if (uri.host == "first.invalid") listOf(
                        Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("localhost", deadPort)),
                        Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("localhost", server.localPort)),
                    ) else listOf(Proxy.NO_PROXY)
                }
                override fun connectFailed(uri: URI, address: SocketAddress, error: IOException) {
                    failed += address
                }
            }
            val executor = Executors.newSingleThreadExecutor()
            val client = NetworkRoute(authentication = true, username = "saved-user",
                password = "saved-secret", dns = "192.0.2.1").createClient(selector, object : Dns {
                override fun lookup(hostname: String): List<InetAddress> {
                    resolved += hostname
                    return listOf(InetAddress.getByAddress(hostname, byteArrayOf(127, 0, 0, 1)))
                }
            })
            try {
                val exchange = executor.submit {
                    repeat(2) { index ->
                        server.soTimeout = 5_000
                        server.accept().use { peer ->
                            val input = peer.getInputStream().bufferedReader()
                            val line = input.readLine()
                            assertEquals(if (index == 0) "GET http://first.invalid/start HTTP/1.1"
                                else "GET /finish HTTP/1.1", line)
                            val headers = generateSequence { input.readLine()?.takeIf { it.isNotEmpty() } }.toList()
                            assertFalse(headers.any { it.startsWith("Proxy-Authorization:", true) })
                            val response = if (index == 0) "HTTP/1.1 302 Found\r\nLocation: http://direct.invalid:${server.localPort}/finish\r\nContent-Length: 0"
                                else "HTTP/1.1 200 OK\r\nContent-Length: 2"
                            peer.getOutputStream().write("$response\r\nConnection: close\r\n\r\n${if (index == 0) "" else "ok"}".toByteArray())
                        }
                    }
                }
                client.newCall(Request.Builder().url("http://first.invalid/start").build()).execute().use {
                    assertEquals("ok", it.body!!.string())
                }
                exchange.get(5, TimeUnit.SECONDS)
                assertEquals(listOf("first.invalid", "direct.invalid"), selected)
                assertEquals(listOf("direct.invalid"), resolved)
                val failedAddress = InetSocketAddress.createUnresolved("localhost", deadPort)
                client.proxySelector.connectFailed(URI("http://first.invalid/"), failedAddress, IOException("unreachable"))
                assertEquals(failedAddress, failed.last())
            } finally {
                client.connectionPool.evictAll()
                client.dispatcher.executorService.shutdownNow()
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun manualHttpProxyUsesUtf8Credentials() {
        val client = NetworkRoute("http", "localhost", 8080, true, "用户", "密码").createClient()
        val challenge = okhttp3.Response.Builder()
            .request(Request.Builder().url("https://media.example/").build())
            .protocol(okhttp3.Protocol.HTTP_1_1).code(407).message("Proxy Authentication Required").build()
        val authenticated = client.proxyAuthenticator.authenticate(null, challenge)!!
        val encoded = java.util.Base64.getEncoder().encodeToString("用户:密码".toByteArray(Charsets.UTF_8))
        assertEquals("Basic $encoded", authenticated.header("Proxy-Authorization"))
    }

    @Test
    fun restoredAuthenticatedProxyWithoutPasswordRejectsRequests() {
        for (mode in listOf("http", "socks5")) {
            try {
                NetworkRoute(mode, "proxy.example", 1080, true, "alice", null).requireCredentialsForRequest()
                fail("Authenticated proxy must stay blocked when its password was not restored")
            } catch (expected: java.io.IOException) {
                assertTrue(expected.message!!.contains("credentials"))
            }
        }
        NetworkRoute("http", "proxy.example", 1080, true, "alice", "secret").requireCredentialsForRequest()
        NetworkRoute().requireCredentialsForRequest()
    }

    @Test
    fun customDnsFollowsCnameAnswersWithoutUsingSystemDns() {
        DatagramSocket(0).use { server ->
            val executor = Executors.newSingleThreadExecutor()
            try {
                val exchange = executor.submit {
                    repeat(2) {
                        val packet = DatagramPacket(ByteArray(512), 512)
                        server.soTimeout = 3_000
                        server.receive(packet)
                        val query = packet.data.copyOf(packet.length)
                        val ipv6 = query[query.size - 3].toInt() == 28
                        val canonical = byteArrayOf(4) + "edge".toByteArray() + byteArrayOf(7) + "example".toByteArray() + byteArrayOf(0)
                        val response = ByteArrayOutputStream().also { bytes ->
                            DataOutputStream(bytes).apply {
                                write(query.copyOf().also { it[2] = 0x81.toByte(); it[3] = 0x80.toByte(); it[7] = 2 })
                                writeShort(0xC00C); writeShort(5); writeShort(1); writeInt(60)
                                writeShort(canonical.size); write(canonical)
                                write(canonical); writeShort(if (ipv6) 28 else 1); writeShort(1); writeInt(60)
                                val address = if (ipv6) ByteArray(16).also { it[15] = 7 } else byteArrayOf(192.toByte(), 0, 2, 7)
                                writeShort(address.size); write(address)
                            }
                        }.toByteArray()
                        server.send(DatagramPacket(response, response.size, packet.socketAddress))
                    }
                }
                val addresses = NetworkRouteDns("127.0.0.1", server.localPort).lookup("media.example")
                assertEquals(2, addresses.size)
                assertEquals("192.0.2.7", addresses.first().hostAddress)
                exchange.get(3, TimeUnit.SECONDS)
            } finally {
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun customDnsResolvesAAndAAAAWithCompressedNames() {
        DatagramSocket(0).use { server ->
            val executor = Executors.newSingleThreadExecutor()
            try {
                val exchange = executor.submit {
                    repeat(2) {
                        val packet = DatagramPacket(ByteArray(512), 512)
                        server.soTimeout = 3_000
                        server.receive(packet)
                        val query = packet.data.copyOf(packet.length)
                        val ipv6 = query[query.size - 3].toInt() == 28
                        val address = if (ipv6) ByteArray(16).also { it[15] = 1 } else byteArrayOf(127, 0, 0, 2)
                        val response = dnsAnswer(query, address, ipv6)
                        server.send(DatagramPacket(response, response.size, packet.socketAddress))
                    }
                }
                val addresses = NetworkRouteDns("127.0.0.1", server.localPort).lookup("media.example")
                assertEquals(listOf(4, 16), addresses.map { it.address.size })
                assertEquals("127.0.0.2", addresses.first().hostAddress)
                exchange.get(3, TimeUnit.SECONDS)
            } finally {
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun customDnsRetriesTruncatedUdpAnswerOverTcp() {
        ServerSocket(0).use { tcp ->
            DatagramSocket(tcp.localPort).use { udp ->
                val executor = Executors.newFixedThreadPool(2)
                try {
                    val udpExchange = executor.submit {
                        repeat(2) {
                            val packet = DatagramPacket(ByteArray(512), 512)
                            udp.soTimeout = 3_000
                            udp.receive(packet)
                            val query = packet.data.copyOf(packet.length)
                            query[2] = 0x83.toByte()
                            query[3] = 0x80.toByte()
                            udp.send(DatagramPacket(query, query.size, packet.socketAddress))
                        }
                    }
                    val tcpExchange = executor.submit {
                        repeat(2) {
                            tcp.soTimeout = 3_000
                            tcp.accept().use { socket ->
                                val input = java.io.DataInputStream(socket.getInputStream())
                                val query = ByteArray(input.readUnsignedShort()).also(input::readFully)
                                val ipv6 = query[query.size - 3].toInt() == 28
                                val response = dnsAnswer(query, if (ipv6) ByteArray(16) else byteArrayOf(10, 0, 0, 1), ipv6)
                                DataOutputStream(socket.getOutputStream()).apply { writeShort(response.size); write(response); flush() }
                            }
                        }
                    }
                    assertEquals(2, NetworkRouteDns("127.0.0.1", udp.localPort).lookup("media.example").size)
                    udpExchange.get(3, TimeUnit.SECONDS)
                    tcpExchange.get(3, TimeUnit.SECONDS)
                } finally {
                    executor.shutdownNow()
                }
            }
        }
    }

    private fun dnsAnswer(query: ByteArray, address: ByteArray, ipv6: Boolean, ttlSeconds: Int = 60): ByteArray =
        ByteArrayOutputStream().also { bytes ->
            DataOutputStream(bytes).apply {
                write(query.copyOf().also { it[2] = 0x81.toByte(); it[3] = 0x80.toByte(); it[7] = 1 })
                writeShort(0xC00C); writeShort(if (ipv6) 28 else 1); writeShort(1)
                writeInt(ttlSeconds); writeShort(address.size); write(address)
            }
        }.toByteArray()

    @Test
    fun customDnsCachesResponsesWithinClampedTtlAndClearsOnRequest() {
        DatagramSocket(0).use { server ->
            val executor = Executors.newSingleThreadExecutor()
            var nowMs = 1_000L
            val queryCount = java.util.concurrent.atomic.AtomicInteger(0)
            try {
                val exchange = executor.submit {
                    repeat(4) {
                        val packet = DatagramPacket(ByteArray(512), 512)
                        server.soTimeout = 3_000
                        server.receive(packet)
                        queryCount.incrementAndGet()
                        val query = packet.data.copyOf(packet.length)
                        val ipv6 = query[query.size - 3].toInt() == 28
                        val address = if (ipv6) ByteArray(16).also { it[15] = 1 } else byteArrayOf(127, 0, 0, 9)
                        // Small TTL (5s) should be clamped to 30s minimum.
                        val response = dnsAnswer(query, address, ipv6, ttlSeconds = 5)
                        server.send(DatagramPacket(response, response.size, packet.socketAddress))
                    }
                }
                val dns = NetworkRouteDns("127.0.0.1", server.localPort, clockMs = { nowMs })
                val first = dns.lookup("cache.example")
                assertEquals(2, first.size)
                assertEquals(2, queryCount.get())

                // Within clamped 30s TTL -> cache hit, zero extra UDP queries.
                nowMs += 25_000L
                val cached = dns.lookup("cache.example")
                assertEquals(first, cached)
                assertEquals(2, queryCount.get())

                // Explicit clearCache() forces re-query.
                dns.clearCache()
                val refreshed = dns.lookup("cache.example")
                assertEquals(2, refreshed.size)
                assertEquals(4, queryCount.get())
                exchange.get(3, TimeUnit.SECONDS)
            } finally {
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun customDnsReturnsIpv4PromptlyWhenAaaaTimesOut() {
        DatagramSocket(0).use { server ->
            val executor = Executors.newSingleThreadExecutor()
            try {
                val exchange = executor.submit {
                    repeat(2) {
                        val packet = DatagramPacket(ByteArray(512), 512)
                        server.soTimeout = 3_000
                        server.receive(packet)
                        val query = packet.data.copyOf(packet.length)
                        val ipv6 = query[query.size - 3].toInt() == 28
                        if (!ipv6) {
                            val response = dnsAnswer(query, byteArrayOf(127, 0, 0, 5), ipv6 = false)
                            server.send(DatagramPacket(response, response.size, packet.socketAddress))
                        }
                        // Drop AAAA packet to simulate IPv6 blackhole.
                    }
                }
                val dns = NetworkRouteDns("127.0.0.1", server.localPort, aaaaGraceTimeoutMs = 150L)
                val startNs = System.nanoTime()
                val addresses = dns.lookup("ipv4-only.example")
                val elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startNs)
                assertEquals(listOf("127.0.0.5"), addresses.map { it.hostAddress })
                assertTrue("Expected prompt return under 1500ms, got ${elapsedMs}ms", elapsedMs < 1_500L)
                exchange.get(3, TimeUnit.SECONDS)
            } finally {
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun customDnsCoalescesConcurrentInFlightLookupsForSameHostname() {
        DatagramSocket(0).use { server ->
            val serverExecutor = Executors.newSingleThreadExecutor()
            val callers = Executors.newFixedThreadPool(4)
            val queryCount = java.util.concurrent.atomic.AtomicInteger(0)
            val allCallersEntered = java.util.concurrent.CountDownLatch(4)
            try {
                val exchange = serverExecutor.submit {
                    val received = mutableListOf<Pair<ByteArray, SocketAddress>>()
                    repeat(2) {
                        val packet = DatagramPacket(ByteArray(512), 512)
                        server.soTimeout = 3_000
                        server.receive(packet)
                        queryCount.incrementAndGet()
                        received += packet.data.copyOf(packet.length) to packet.socketAddress
                    }
                    assertTrue(allCallersEntered.await(3, TimeUnit.SECONDS))
                    for ((query, address) in received) {
                        val ipv6 = query[query.size - 3].toInt() == 28
                        val ip = if (ipv6) ByteArray(16).also { it[15] = 4 } else byteArrayOf(127, 0, 0, 4)
                        val response = dnsAnswer(query, ip, ipv6)
                        server.send(DatagramPacket(response, response.size, address))
                    }
                }
                val dns = NetworkRouteDns(
                    "127.0.0.1",
                    server.localPort,
                    clockMs = {
                        allCallersEntered.countDown()
                        System.nanoTime() / 1_000_000L
                    }
                )
                val gate = java.util.concurrent.CountDownLatch(1)
                val futures = List(4) {
                    callers.submit<List<InetAddress>> {
                        gate.await(2, TimeUnit.SECONDS)
                        dns.lookup("coalesce.example")
                    }
                }
                gate.countDown()
                val results = futures.map { it.get(3, TimeUnit.SECONDS) }
                assertTrue(results.all { it == results.first() })
                assertEquals(2, queryCount.get())
                exchange.get(3, TimeUnit.SECONDS)
            } finally {
                callers.shutdownNow()
                serverExecutor.shutdownNow()
            }
        }
    }

    @Test
    fun socksAuthenticationSendsCredentialsAndUnresolvedDestination() {
        ServerSocket(0).use { server ->
            val executor = Executors.newSingleThreadExecutor()
            try {
                val exchange = executor.submit<String> {
                    server.accept().use { peer ->
                        val input = peer.getInputStream()
                        val output = peer.getOutputStream()
                        assertEquals(5, input.read())
                        val methods = ByteArray(input.read()).also { java.io.DataInputStream(input).readFully(it) }
                        assertTrue(methods.contains(2))
                        output.write(byteArrayOf(5, 2))
                        assertEquals(1, input.read())
                        val username = ByteArray(input.read()).also { java.io.DataInputStream(input).readFully(it) }
                        val password = ByteArray(input.read()).also { java.io.DataInputStream(input).readFully(it) }
                        assertEquals("alice", String(username))
                        assertEquals("secret", String(password))
                        output.write(byteArrayOf(1, 0))
                        assertEquals(5, input.read())
                        assertEquals(1, input.read())
                        assertEquals(0, input.read())
                        assertEquals(3, input.read())
                        val destination = ByteArray(input.read()).also { java.io.DataInputStream(input).readFully(it) }
                        assertEquals(443, java.io.DataInputStream(input).readUnsignedShort())
                        output.write(byteArrayOf(5, 0, 0, 1, 127, 0, 0, 1, 0, 80))
                        val http = input.bufferedReader()
                        assertEquals("GET /sample HTTP/1.1", http.readLine())
                        while (!http.readLine().isNullOrEmpty()) { }
                        output.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".toByteArray())
                        String(destination)
                    }
                }
                val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY)
                    .socketFactory(Socks5SocketFactory("127.0.0.1", server.localPort, "alice", "secret"))
                    .dns(object : Dns {
                        override fun lookup(hostname: String): List<InetAddress> =
                            listOf(InetAddress.getByAddress(hostname, byteArrayOf(0, 0, 0, 0)))
                    }).build()
                client.newCall(Request.Builder().url("http://media.example:443/sample").build()).execute().use {
                    assertEquals("ok", it.body!!.string())
                }
                assertEquals("media.example", exchange.get(3, TimeUnit.SECONDS))
            } finally {
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun systemSocksProxyHostsUseSystemDnsAndIgnoreNonInetSocketAddresses() {
        val customDnsLookups = mutableListOf<String>()
        val customSocketAddress = object : SocketAddress() {}
        val selector = object : ProxySelector() {
            override fun select(uri: URI): List<Proxy> = listOf(
                Proxy(Proxy.Type.SOCKS, InetSocketAddress.createUnresolved("localhost", 1080)),
                object : Proxy(Type.SOCKS, InetSocketAddress.createUnresolved("placeholder", 1080)) {
                    override fun address(): SocketAddress = customSocketAddress
                },
            )
            override fun connectFailed(uri: URI, address: SocketAddress, error: IOException) = Unit
        }
        val client = NetworkRoute(mode = "system", dns = "192.0.2.1").createClient(
            systemProxySelector = selector,
            directDns = object : Dns {
                override fun lookup(hostname: String): List<InetAddress> {
                    customDnsLookups += hostname
                    return listOf(InetAddress.getByAddress(hostname, byteArrayOf(192.toByte(), 0, 2, 10)))
                }
            }
        )
        try {
            val selected = client.proxySelector.select(URI("https://media.example/track.mp3"))
            assertEquals(2, selected.size)

            val proxyAddresses = client.dns.lookup("localhost")
            assertTrue(proxyAddresses.isNotEmpty())
            assertTrue(customDnsLookups.isEmpty())

            val targetAddresses = client.dns.lookup("media.example")
            assertEquals("192.0.2.10", targetAddresses.single().hostAddress)
            assertEquals(listOf("media.example"), customDnsLookups)
        } finally {
            client.connectionPool.evictAll()
            client.dispatcher.executorService.shutdownNow()
        }
    }

    @Test
    fun customDnsMatchesIdnPunycodeAnswerOwnerNames() {
        DatagramSocket(0).use { server ->
            val executor = Executors.newSingleThreadExecutor()
            try {
                val exchange = executor.submit {
                    repeat(2) {
                        val packet = DatagramPacket(ByteArray(512), 512)
                        server.soTimeout = 3_000
                        server.receive(packet)
                        val query = packet.data.copyOf(packet.length)
                        val ipv6 = query[query.size - 3].toInt() == 28
                        val address = if (ipv6) ByteArray(16).also { it[15] = 9 } else byteArrayOf(127, 0, 0, 9)
                        val response = dnsAnswer(query, address, ipv6)
                        server.send(DatagramPacket(response, response.size, packet.socketAddress))
                    }
                }
                val addresses = NetworkRouteDns("127.0.0.1", server.localPort).lookup("例え.jp")
                assertEquals(2, addresses.size)
                assertEquals("127.0.0.9", addresses.first().hostAddress)
                exchange.get(3, TimeUnit.SECONDS)
            } finally {
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun lanAndPrivateTargetsBypassConfiguredHttpSocksAndCustomDns() {
        assertTrue(isLocalOrPrivateHost("127.0.0.1"))
        assertTrue(isLocalOrPrivateHost("localhost"))
        assertTrue(isLocalOrPrivateHost("nas.local"))
        assertTrue(isLocalOrPrivateHost("192.168.1.50"))
        assertTrue(isLocalOrPrivateHost("10.0.0.8"))
        assertTrue(isLocalOrPrivateHost("172.16.5.4"))
        assertTrue(isLocalOrPrivateHost("100.64.10.20"))
        assertTrue(isLocalOrPrivateHost("[::1]"))
        assertTrue(isLocalOrPrivateHost("[fd12:3456::1]"))
        assertTrue(isLocalOrPrivateHost("[fe80::1%wlan0]"))
        assertFalse(isLocalOrPrivateHost("172.32.0.1"))
        assertFalse(isLocalOrPrivateHost("8.8.8.8"))
        assertFalse(isLocalOrPrivateHost("api.asmr.one"))

        val deadProxyPort = ServerSocket(0).use { it.localPort }
        val customDnsLookups = mutableListOf<String>()
        val customDns = object : Dns {
            override fun lookup(hostname: String): List<InetAddress> {
                customDnsLookups += hostname
                return listOf(InetAddress.getByAddress(hostname, byteArrayOf(192.toByte(), 0, 2, 77)))
            }
        }

        // HTTP proxy route bypasses proxySelector for private/LAN hosts while keeping proxy for public hosts.
        val httpProxyClient = NetworkRoute("http", "127.0.0.1", deadProxyPort).createClient()
        try {
            assertEquals(listOf(Proxy.NO_PROXY), httpProxyClient.proxySelector.select(URI("http://192.168.1.25:42891/api/v1/info")))
            assertEquals(listOf(Proxy.NO_PROXY), httpProxyClient.proxySelector.select(URI("http://nas.local:5005/webdav/")))
            assertEquals(Proxy.Type.HTTP, httpProxyClient.proxySelector.select(URI("https://api.asmr.one/works")).single().type())
        } finally {
            httpProxyClient.connectionPool.evictAll()
            httpProxyClient.dispatcher.executorService.shutdownNow()
        }

        // System proxy + custom DNS bypasses both proxySelector and custom DNS for LAN/loopback targets.
        val systemClient = NetworkRoute(mode = "system", dns = "192.0.2.53").createClient(
            systemProxySelector = object : ProxySelector() {
                override fun select(uri: URI): List<Proxy> =
                    listOf(Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("127.0.0.1", deadProxyPort)))
                override fun connectFailed(uri: URI, address: SocketAddress, error: IOException) {}
            },
            directDns = customDns,
        )
        try {
            assertEquals(listOf(Proxy.NO_PROXY), systemClient.proxySelector.select(URI("http://10.1.2.3:42891/")))
            val loopbackResolved = systemClient.dns.lookup("127.0.0.1")
            assertEquals("127.0.0.1", loopbackResolved.first().hostAddress)
            assertTrue(customDnsLookups.isEmpty())
        } finally {
            systemClient.connectionPool.evictAll()
            systemClient.dispatcher.executorService.shutdownNow()
        }

        // System proxy with default DNS still bypasses proxySelector for LAN targets.
        val defaultDnsSystemClient = NetworkRoute(mode = "system", dns = "").createClient(
            systemProxySelector = object : ProxySelector() {
                override fun select(uri: URI): List<Proxy> =
                    listOf(Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("127.0.0.1", deadProxyPort)))
                override fun connectFailed(uri: URI, address: SocketAddress, error: IOException) {}
            },
        )
        try {
            assertEquals(
                listOf(Proxy.NO_PROXY),
                defaultDnsSystemClient.proxySelector.select(URI("http://192.168.1.20:17580/api/v1/stream/abc")),
            )
            assertEquals(
                Proxy.Type.HTTP,
                defaultDnsSystemClient.proxySelector.select(URI("https://api.asmr.one/works")).single().type(),
            )
        } finally {
            defaultDnsSystemClient.connectionPool.evictAll()
            defaultDnsSystemClient.dispatcher.executorService.shutdownNow()
        }

        // SOCKS5 socket factory connects directly to loopback/LAN server even when SOCKS5 proxy is unreachable.
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { lanServer ->
            val executor = Executors.newSingleThreadExecutor()
            val socksClient = NetworkRoute("socks5", "127.0.0.1", deadProxyPort, true, "u", "p").createClient()
            try {
                val serve = executor.submit {
                    lanServer.soTimeout = 5_000
                    lanServer.accept().use { peer ->
                        val reader = peer.getInputStream().bufferedReader()
                        assertEquals("GET /ping HTTP/1.1", reader.readLine())
                        generateSequence { reader.readLine()?.takeIf { it.isNotEmpty() } }.count()
                        peer.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\npong".toByteArray())
                    }
                }
                socksClient.newCall(Request.Builder().url("http://127.0.0.1:${lanServer.localPort}/ping").build()).execute().use { resp ->
                    assertEquals(200, resp.code)
                    assertEquals("pong", resp.body!!.string())
                }
                serve.get(5, TimeUnit.SECONDS)
            } finally {
                socksClient.connectionPool.evictAll()
                socksClient.dispatcher.executorService.shutdownNow()
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun systemProxyHandlesUppercaseSchemeInvalidUriAndInvalidProxyAddress() {
        val original = ProxySelector.getDefault()
        try {
            ProxySelector.setDefault(object : ProxySelector() {
                override fun select(uri: URI): List<Proxy> = listOf(
                    Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("", 8080)),
                    Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("proxy.example", 0)),
                    Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved("proxy.example", 8080)),
                )
                override fun connectFailed(uri: URI, sa: SocketAddress?, ioe: IOException?) {}
            })
            assertEquals("PROXY proxy.example:8080", NetworkRouteRuntime.systemProxy("HTTPS://api.asmr.one/works"))
            try {
                NetworkRouteRuntime.systemProxy("http://bad host/path")
                fail("Malformed URI syntax must raise IllegalArgumentException")
            } catch (_: IllegalArgumentException) {
            }
        } finally {
            ProxySelector.setDefault(original)
        }
    }
}
