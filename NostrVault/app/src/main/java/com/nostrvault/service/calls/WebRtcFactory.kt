package com.nostrvault.service.calls

import android.content.Context
import android.util.Log
import dagger.hilt.android.qualifiers.ApplicationContext
import org.webrtc.DefaultVideoDecoderFactory
import org.webrtc.DefaultVideoEncoderFactory
import org.webrtc.EglBase
import org.webrtc.PeerConnectionFactory
import org.webrtc.audio.JavaAudioDeviceModule
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The one libwebrtc [PeerConnectionFactory] of the app, made on first use (not at launch: the native
 * library is only loaded once someone calls). Hardware echo cancel and noise suppression where the
 * phone has them.
 *
 * The loopback adapter is ignored unless the FIPS path is on: the FIPS call door (engine F2) hands
 * WebRTC a 127.0.0.1 port, the STUN-only path never needs one. Host candidates never leave the phone
 * either way ([CandidatePolicy]).
 */
@Singleton
class WebRtcFactory @Inject constructor(@ApplicationContext private val context: Context) {
    private var factory: PeerConnectionFactory? = null
    private var factoryAllowsLoopback = false
    private var egl: EglBase? = null

    val eglContext: EglBase.Context
        @Synchronized get() = (egl ?: EglBase.create().also { egl = it }).eglBaseContext

    @Synchronized
    fun get(allowLoopback: Boolean = false): PeerConnectionFactory {
        factory?.let { if (factoryAllowsLoopback == allowLoopback) return it else it.dispose() }
        if (!initialized) {
            PeerConnectionFactory.initialize(
                PeerConnectionFactory.InitializationOptions.builder(context).createInitializationOptions(),
            )
            initialized = true
        }
        val audio = JavaAudioDeviceModule.builder(context)
            .setUseHardwareAcousticEchoCanceler(JavaAudioDeviceModule.isBuiltInAcousticEchoCancelerSupported())
            .setUseHardwareNoiseSuppressor(JavaAudioDeviceModule.isBuiltInNoiseSuppressorSupported())
            .createAudioDeviceModule()
        val options = PeerConnectionFactory.Options().apply {
            networkIgnoreMask = if (allowLoopback) 0 else PeerConnectionFactory.Options.ADAPTER_TYPE_LOOPBACK
        }
        val f = PeerConnectionFactory.builder()
            .setOptions(options)
            .setAudioDeviceModule(audio)
            .setVideoEncoderFactory(DefaultVideoEncoderFactory(eglContext, true, true))
            .setVideoDecoderFactory(DefaultVideoDecoderFactory(eglContext))
            .createPeerConnectionFactory()
        audio.release() // the factory holds its own reference
        Log.d(TAG, "WebRTC factory ready (loopback ${if (allowLoopback) "allowed" else "ignored"})")
        factory = f
        factoryAllowsLoopback = allowLoopback
        return f
    }

    private companion object {
        const val TAG = "Calls"
        @Volatile var initialized = false
    }
}
