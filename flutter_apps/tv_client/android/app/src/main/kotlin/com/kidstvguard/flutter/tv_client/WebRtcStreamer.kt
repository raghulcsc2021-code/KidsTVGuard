package com.kidstvguard.flutter.tv_client

import android.content.Context
import android.graphics.Bitmap
import android.util.Log
import org.json.JSONObject
import org.webrtc.DataChannel
import org.webrtc.DefaultVideoDecoderFactory
import org.webrtc.DefaultVideoEncoderFactory
import org.webrtc.EglBase
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.NV21Buffer
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.RtpReceiver
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.VideoFrame
import org.webrtc.VideoSource
import org.webrtc.VideoTrack
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Low-latency WebRTC video sender that reuses Bitmap frames captured by
 * TvScreenCastService's existing single VirtualDisplay/ImageReader.
 *
 * Signaling runs over the existing MQTT relay topics (kidstvguard/<room>/webrtc/...).
 */
class WebRtcStreamer(
    private val context: Context,
    private val sendSignal: (subtopic: String, json: String) -> Unit,
    private val onConnectionStateChanged: (connected: Boolean) -> Unit
) {
    companion object {
        private const val TAG = "WebRtcStreamer"
        private val initialized = AtomicBoolean(false)
    }

    private var eglBase: EglBase? = null
    private var factory: PeerConnectionFactory? = null
    private var videoSource: VideoSource? = null
    private var videoTrack: VideoTrack? = null
    private var peerConnection: PeerConnection? = null
    private val pendingIce = mutableListOf<IceCandidate>()
    private val connected = AtomicBoolean(false)
    private val negotiating = AtomicBoolean(false)

    val isConnected: Boolean get() = connected.get()
    val isActive: Boolean get() = peerConnection != null

    @Synchronized
    private fun ensureInitialized() {
        if (factory != null) return
        if (!initialized.getAndSet(true)) {
            PeerConnectionFactory.initialize(
                PeerConnectionFactory.InitializationOptions.builder(context.applicationContext)
                    .setEnableInternalTracer(false)
                    .createInitializationOptions()
            )
        }
        val egl = EglBase.create()
        eglBase = egl
        val encoderFactory = DefaultVideoEncoderFactory(egl.eglBaseContext, true, true)
        val decoderFactory = DefaultVideoDecoderFactory(egl.eglBaseContext)
        factory = PeerConnectionFactory.builder()
            .setVideoEncoderFactory(encoderFactory)
            .setVideoDecoderFactory(decoderFactory)
            .createPeerConnectionFactory()

        videoSource = factory!!.createVideoSource(true)
        videoTrack = factory!!.createVideoTrack("kidstv_video", videoSource)
        videoTrack?.setEnabled(true)
    }

    fun handleSignal(kind: String, jsonStr: String) {
        try {
            val json = JSONObject(jsonStr)
            when (kind) {
                "req" -> {
                    val action = json.optString("action", "start")
                    if (action == "stop") {
                        closePeer()
                    } else {
                        startOffer()
                    }
                }
                "answer" -> {
                    val sdp = json.optString("sdp", "")
                    if (sdp.isNotEmpty()) {
                        applyAnswer(sdp)
                    }
                }
                "ice" -> {
                    val candidate = json.optString("candidate", "")
                    val sdpMid = json.optString("sdpMid", "0")
                    val sdpMLineIndex = json.optInt("sdpMLineIndex", 0)
                    if (candidate.isNotEmpty()) {
                        addRemoteIce(IceCandidate(sdpMid, sdpMLineIndex, candidate))
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed handling signal $kind: ${e.message}")
        }
    }

    @Synchronized
    private fun startOffer() {
        try {
            closePeer()
            ensureInitialized()
            negotiating.set(true)

            val iceServers = listOf(
                PeerConnection.IceServer.builder("stun:stun.l.google.com:19302").createIceServer(),
                PeerConnection.IceServer.builder("stun:stun1.l.google.com:19302").createIceServer()
            )
            val rtcConfig = PeerConnection.RTCConfiguration(iceServers).apply {
                sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
                continualGatheringPolicy = PeerConnection.ContinualGatheringPolicy.GATHER_CONTINUALLY
            }

            val pc = factory!!.createPeerConnection(rtcConfig, object : PeerConnection.Observer {
                override fun onSignalingChange(state: PeerConnection.SignalingState?) {}

                override fun onIceConnectionChange(state: PeerConnection.IceConnectionState?) {
                    val ok = state == PeerConnection.IceConnectionState.CONNECTED ||
                        state == PeerConnection.IceConnectionState.COMPLETED
                    connected.set(ok)
                    onConnectionStateChanged(ok)
                    if (state == PeerConnection.IceConnectionState.FAILED ||
                        state == PeerConnection.IceConnectionState.CLOSED
                    ) {
                        connected.set(false)
                        onConnectionStateChanged(false)
                    }
                }

                override fun onIceConnectionReceivingChange(receiving: Boolean) {}
                override fun onIceGatheringChange(state: PeerConnection.IceGatheringState?) {}

                override fun onIceCandidate(candidate: IceCandidate?) {
                    if (candidate == null) return
                    val payload = JSONObject().apply {
                        put("sdpMid", candidate.sdpMid ?: "0")
                        put("sdpMLineIndex", candidate.sdpMLineIndex)
                        put("candidate", candidate.sdp)
                    }.toString()
                    sendSignal("ice/tv", payload)
                }

                override fun onIceCandidatesRemoved(candidates: Array<out IceCandidate>?) {}
                override fun onAddStream(stream: MediaStream?) {}
                override fun onRemoveStream(stream: MediaStream?) {}
                override fun onDataChannel(dc: DataChannel?) {}
                override fun onRenegotiationNeeded() {}
                override fun onAddTrack(receiver: RtpReceiver?, streams: Array<out MediaStream>?) {}
            }) ?: return

            peerConnection = pc
            videoTrack?.let { pc.addTrack(it, listOf("kidstv_stream")) }

            val constraints = MediaConstraints().apply {
                mandatory.add(MediaConstraints.KeyValuePair("OfferToReceiveVideo", "false"))
                mandatory.add(MediaConstraints.KeyValuePair("OfferToReceiveAudio", "false"))
            }

            pc.createOffer(object : SdpObserver {
                override fun onCreateSuccess(desc: SessionDescription?) {
                    if (desc == null) return
                    pc.setLocalDescription(object : SdpObserver {
                        override fun onCreateSuccess(p0: SessionDescription?) {}
                        override fun onSetSuccess() {
                            val payload = JSONObject().apply {
                                put("type", "offer")
                                put("sdp", desc.description)
                            }.toString()
                            sendSignal("offer", payload)
                        }
                        override fun onCreateFailure(err: String?) {}
                        override fun onSetFailure(err: String?) {
                            negotiating.set(false)
                        }
                    }, desc)
                }
                override fun onSetSuccess() {}
                override fun onCreateFailure(err: String?) {
                    negotiating.set(false)
                }
                override fun onSetFailure(err: String?) {}
            }, constraints)
        } catch (e: Exception) {
            negotiating.set(false)
            Log.w(TAG, "startOffer failed: ${e.message}")
        }
    }

    @Synchronized
    private fun applyAnswer(sdp: String) {
        val pc = peerConnection ?: return
        val answer = SessionDescription(SessionDescription.Type.ANSWER, sdp)
        pc.setRemoteDescription(object : SdpObserver {
            override fun onCreateSuccess(p0: SessionDescription?) {}
            override fun onSetSuccess() {
                negotiating.set(false)
                synchronized(pendingIce) {
                    pendingIce.forEach { pc.addIceCandidate(it) }
                    pendingIce.clear()
                }
            }
            override fun onCreateFailure(err: String?) {}
            override fun onSetFailure(err: String?) {
                negotiating.set(false)
            }
        }, answer)
    }

    private fun addRemoteIce(candidate: IceCandidate) {
        val pc = peerConnection
        if (pc != null && pc.remoteDescription != null) {
            pc.addIceCandidate(candidate)
        } else {
            synchronized(pendingIce) {
                if (pendingIce.size < 64) pendingIce.add(candidate)
            }
        }
    }

    /**
     * Pushes an ARGB_8888 Bitmap from TvScreenCastService into the active WebRTC VideoTrack.
     * Safe no-op when no viewer is connected.
     */
    fun pushBitmap(bitmap: Bitmap) {
        if (!connected.get()) return
        val source = videoSource ?: return
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0 || (w % 2 != 0) || (h % 2 != 0)) return
        try {
            val nv21 = bitmapToNv21(bitmap, w, h)
            val buffer = NV21Buffer(nv21, w, h, null)
            val timestampNs = TimeUnit.MILLISECONDS.toNanos(System.currentTimeMillis())
            val frame = VideoFrame(buffer, 0, timestampNs)
            source.capturerObserver.onFrameCaptured(frame)
            frame.release()
        } catch (_: Exception) {
        }
    }

    private fun bitmapToNv21(bitmap: Bitmap, width: Int, height: Int): ByteArray {
        val argb = IntArray(width * height)
        bitmap.getPixels(argb, 0, width, 0, 0, width, height)
        val ySize = width * height
        val nv21 = ByteArray(ySize + ySize / 2)
        var yIndex = 0
        var uvIndex = ySize
        var index = 0
        for (j in 0 until height) {
            for (i in 0 until width) {
                val c = argb[index++]
                val r = (c shr 16) and 0xFF
                val g = (c shr 8) and 0xFF
                val b = c and 0xFF
                val y = ((66 * r + 129 * g + 25 * b + 128) shr 8) + 16
                nv21[yIndex++] = y.coerceIn(0, 255).toByte()
                if (j % 2 == 0 && i % 2 == 0 && uvIndex + 1 < nv21.size) {
                    val v = ((112 * r - 94 * g - 18 * b + 128) shr 8) + 128
                    val u = ((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128
                    nv21[uvIndex++] = v.coerceIn(0, 255).toByte()
                    nv21[uvIndex++] = u.coerceIn(0, 255).toByte()
                }
            }
        }
        return nv21
    }

    @Synchronized
    fun closePeer() {
        connected.set(false)
        negotiating.set(false)
        synchronized(pendingIce) { pendingIce.clear() }
        try {
            peerConnection?.close()
            peerConnection?.dispose()
        } catch (_: Exception) {
        }
        peerConnection = null
    }

    @Synchronized
    fun dispose() {
        closePeer()
        try {
            videoTrack?.dispose()
            videoSource?.dispose()
            factory?.dispose()
            eglBase?.release()
        } catch (_: Exception) {
        }
        videoTrack = null
        videoSource = null
        factory = null
        eglBase = null
    }
}
