package com.kidstvguard.flutter.tv_client

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.random.Random

class MqttRelayClient(
    private val roomCode: String,
    private val onCommand: (String) -> Unit,
    private val onStateChanged: (Boolean, String) -> Unit,
    private val onWebRtcSignal: ((String, String) -> Unit)? = null
) {
    private val running = AtomicBoolean(false)
    private val connected = AtomicBoolean(false)
    private val writeLock = Object()
    private var socket: Socket? = null
    private var out: OutputStream? = null
    private var workerThread: Thread? = null
    private var pingThread: Thread? = null

    private val brokers = listOf(
        "broker.emqx.io" to 1883,
        "broker.hivemq.com" to 1883
    )

    val isConnected: Boolean get() = connected.get()

    fun start() {
        if (running.getAndSet(true)) return
        workerThread = Thread {
            var idx = 0
            while (running.get()) {
                val (host, port) = brokers[idx % brokers.size]
                idx++
                try {
                    connectAndLoop(host, port)
                } catch (_: Exception) {
                } finally {
                    connected.set(false)
                    onStateChanged(false, "Reconnecting relay...")
                    closeSocket()
                }
                if (running.get()) {
                    try {
                        Thread.sleep(3000L)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }
        }.apply {
            isDaemon = true
            start()
        }
    }

    fun stop() {
        running.set(false)
        connected.set(false)
        closeSocket()
        workerThread?.interrupt()
        pingThread?.interrupt()
    }

    fun publishStatus(json: String) {
        if (!connected.get()) return
        publish("kidstvguard/$roomCode/status", json.toByteArray(Charsets.UTF_8))
    }

    fun publishFrame(jpeg: ByteArray) {
        if (!connected.get()) return
        publish("kidstvguard/$roomCode/frame", jpeg)
    }

    fun publishAudio(pcm: ByteArray) {
        if (!connected.get() || pcm.isEmpty()) return
        publish("kidstvguard/$roomCode/audio", pcm)
    }

    fun publishWebRtcSignal(subtopic: String, json: String) {
        if (!connected.get()) return
        publish("kidstvguard/$roomCode/webrtc/$subtopic", json.toByteArray(Charsets.UTF_8))
    }

    private fun connectAndLoop(host: String, port: Int) {
        onStateChanged(false, "Connecting relay ($host)...")
        val s = Socket()
        s.tcpNoDelay = true
        s.soTimeout = 60000
        s.connect(InetSocketAddress(host, port), 8000)
        socket = s
        val input = DataInputStream(s.getInputStream())
        val output = s.getOutputStream()
        out = output

        val clientId = "ktvg_tv_${roomCode}_${Random.nextInt(1000, 9999)}"
        sendPacket(buildConnectPacket(clientId))

        // Wait for CONNACK
        val firstByte = input.readUnsignedByte()
        val remLen = readRemainingLength(input)
        val connack = ByteArray(remLen)
        input.readFully(connack)
        if ((firstByte and 0xF0) != 0x20 || remLen < 2 || connack[1].toInt() != 0) {
            throw IllegalStateException("MQTT CONNACK failed")
        }

        // Subscribe to commands and WebRTC signaling
        sendPacket(buildSubscribePacket(1, "kidstvguard/$roomCode/cmd"))
        sendPacket(buildSubscribePacket(2, "kidstvguard/$roomCode/webrtc/req"))
        sendPacket(buildSubscribePacket(3, "kidstvguard/$roomCode/webrtc/answer"))
        sendPacket(buildSubscribePacket(4, "kidstvguard/$roomCode/webrtc/ice/phone"))
        connected.set(true)
        onStateChanged(true, "Cloud Relay Active (Room: $roomCode)")

        pingThread = Thread {
            while (running.get() && connected.get()) {
                try {
                    Thread.sleep(25000L)
                    if (connected.get()) {
                        sendPacket(byteArrayOf(0xC0.toByte(), 0x00))
                    }
                } catch (_: Exception) {
                    break
                }
            }
        }.apply {
            isDaemon = true
            start()
        }

        while (running.get()) {
            val header = input.readUnsignedByte()
            val len = readRemainingLength(input)
            val payload = ByteArray(len)
            if (len > 0) input.readFully(payload)

            val packetType = header and 0xF0
            if (packetType == 0x30 && payload.size >= 2) {
                val topicLen = ((payload[0].toInt() and 0xFF) shl 8) or (payload[1].toInt() and 0xFF)
                var pos = 2 + topicLen
                val qos = (header ushr 1) and 0x03
                if (qos > 0) pos += 2
                if (pos <= payload.size) {
                    val topic = String(payload, 2, topicLen, Charsets.UTF_8)
                    val msg = String(payload, pos, payload.size - pos, Charsets.UTF_8)
                    when {
                        topic.endsWith("/webrtc/req") -> onWebRtcSignal?.invoke("req", msg)
                        topic.endsWith("/webrtc/answer") -> onWebRtcSignal?.invoke("answer", msg)
                        topic.endsWith("/webrtc/ice/phone") -> onWebRtcSignal?.invoke("ice", msg)
                        else -> onCommand(msg)
                    }
                }
            }
        }
    }

    private fun publish(topic: String, payload: ByteArray) {
        try {
            val topicBytes = topic.toByteArray(Charsets.UTF_8)
            val remLen = 2 + topicBytes.size + payload.size
            val bos = ByteArrayOutputStream(5 + remLen)
            bos.write(0x30) // PUBLISH QoS 0
            writeRemainingLength(bos, remLen)
            bos.write((topicBytes.size ushr 8) and 0xFF)
            bos.write(topicBytes.size and 0xFF)
            bos.write(topicBytes)
            bos.write(payload)
            sendPacket(bos.toByteArray())
        } catch (_: Exception) {
            connected.set(false)
        }
    }

    private fun sendPacket(bytes: ByteArray) {
        synchronized(writeLock) {
            val o = out ?: return
            o.write(bytes)
            o.flush()
        }
    }

    private fun buildConnectPacket(clientId: String): ByteArray {
        val idBytes = clientId.toByteArray(Charsets.UTF_8)
        val varHeaderAndPayload = ByteArrayOutputStream()
        // Protocol name "MQTT"
        varHeaderAndPayload.write(byteArrayOf(0x00, 0x04, 0x4D, 0x51, 0x54, 0x54))
        varHeaderAndPayload.write(0x04) // Protocol level 4 (3.1.1)
        varHeaderAndPayload.write(0x02) // Clean session
        varHeaderAndPayload.write(byteArrayOf(0x00, 0x3C)) // KeepAlive 60s
        varHeaderAndPayload.write((idBytes.size ushr 8) and 0xFF)
        varHeaderAndPayload.write(idBytes.size and 0xFF)
        varHeaderAndPayload.write(idBytes)

        val body = varHeaderAndPayload.toByteArray()
        val bos = ByteArrayOutputStream(5 + body.size)
        bos.write(0x10)
        writeRemainingLength(bos, body.size)
        bos.write(body)
        return bos.toByteArray()
    }

    private fun buildSubscribePacket(msgId: Int, topic: String): ByteArray {
        val topicBytes = topic.toByteArray(Charsets.UTF_8)
        val remLen = 2 + 2 + topicBytes.size + 1
        val bos = ByteArrayOutputStream(5 + remLen)
        bos.write(0x82)
        writeRemainingLength(bos, remLen)
        bos.write((msgId ushr 8) and 0xFF)
        bos.write(msgId and 0xFF)
        bos.write((topicBytes.size ushr 8) and 0xFF)
        bos.write(topicBytes.size and 0xFF)
        bos.write(topicBytes)
        bos.write(0x00) // QoS 0
        return bos.toByteArray()
    }

    private fun readRemainingLength(input: DataInputStream): Int {
        var multiplier = 1
        var value = 0
        do {
            val encoded = input.readUnsignedByte()
            value += (encoded and 127) * multiplier
            multiplier *= 128
        } while ((encoded and 128) != 0)
        return value
    }

    private fun writeRemainingLength(out: ByteArrayOutputStream, len: Int) {
        var x = len
        do {
            var encodedByte = x % 128
            x /= 128
            if (x > 0) encodedByte = encodedByte or 128
            out.write(encodedByte)
        } while (x > 0)
    }

    private fun closeSocket() {
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
        out = null
    }
}
