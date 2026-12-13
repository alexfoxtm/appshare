package sill.android

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import sill.protocol.AudioPlaybackWire
import java.nio.ByteBuffer

/** A synchronous AAC-ELD decoder, confined to the audio worker. */
internal class EldAudioDecoder(
    name: String,
    private val format: AudioPlaybackWire.Format,
    private var skipFrames: Int,
) : AutoCloseable {
    private val codec = MediaCodec.createByCodecName(name)
    private val output = MediaCodec.BufferInfo()
    private var submittedFrames = 0L

    init {
        try {
            val config = MediaFormat.createAudioFormat(MIME, AudioPlaybackWire.SAMPLE_RATE, AudioPlaybackWire.CHANNELS)
            config.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectELD)
            config.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            config.setByteBuffer("csd-0", ByteBuffer.wrap(format.asc))
            codec.configure(config, null, null, 0)
            codec.start()
        } catch (e: Exception) {
            codec.release()
            throw e
        }
    }

    fun decode(packet: ByteArray, consume: (ByteBuffer) -> Unit): Boolean {
        var inputIndex = codec.dequeueInputBuffer(0)
        if (inputIndex == MediaCodec.INFO_TRY_AGAIN_LATER) {
            drain(0, consume)
            inputIndex = codec.dequeueInputBuffer(5_000)
        }
        if (inputIndex == MediaCodec.INFO_TRY_AGAIN_LATER) return false
        check(inputIndex >= 0)
        val input = checkNotNull(codec.getInputBuffer(inputIndex))
        input.clear()
        check(input.remaining() >= packet.size)
        input.put(packet)
        codec.queueInputBuffer(inputIndex, 0, packet.size, submittedFrames * 1_000_000 / AudioPlaybackWire.SAMPLE_RATE, 0)
        submittedFrames += format.framesPerPacket
        drain(5_000, consume)
        return true
    }

    @Suppress("DEPRECATION") // A synchronous codec can still report INFO_OUTPUT_BUFFERS_CHANGED.
    private fun drain(initialWaitUs: Long, consume: (ByteBuffer) -> Unit) {
        var waitUs = initialWaitUs
        while (true) {
            when (val index = codec.dequeueOutputBuffer(output, waitUs)) {
                MediaCodec.INFO_TRY_AGAIN_LATER -> return
                MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val pcm = codec.outputFormat
                    check(pcm.getInteger(MediaFormat.KEY_SAMPLE_RATE) == AudioPlaybackWire.SAMPLE_RATE)
                    check(pcm.getInteger(MediaFormat.KEY_CHANNEL_COUNT) == AudioPlaybackWire.CHANNELS)
                    check(pcm.getInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT) == AudioFormat.ENCODING_PCM_16BIT)
                }
                MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                else -> {
                    check(index >= 0)
                    try {
                        if (output.size > 0 && output.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            val pcm = checkNotNull(codec.getOutputBuffer(index))
                            check(output.size % PCM_FRAME_BYTES == 0)
                            val drop = minOf(skipFrames, output.size / PCM_FRAME_BYTES)
                            skipFrames -= drop
                            pcm.limit(output.offset + output.size)
                            pcm.position(output.offset + drop * PCM_FRAME_BYTES)
                            if (pcm.hasRemaining()) consume(pcm)
                        }
                    } finally {
                        codec.releaseOutputBuffer(index, false)
                    }
                    waitUs = 0
                }
            }
        }
    }

    override fun close() = codec.release()

    companion object {
        private const val MIME = "audio/mp4a-latm"
        const val PCM_FRAME_BYTES = AudioPlaybackWire.CHANNELS * Short.SIZE_BYTES

        fun supportedDecoder(): String? = runCatching {
            val names = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.mapNotNull { info ->
                if (info.isEncoder || MIME !in info.supportedTypes) return@mapNotNull null
                val caps = info.getCapabilitiesForType(MIME)
                val audio = caps.audioCapabilities ?: return@mapNotNull null
                val profile = caps.profileLevels.any { it.profile == MediaCodecInfo.CodecProfileLevel.AACObjectELD }
                val supportsRate = audio.isSampleRateSupported(AudioPlaybackWire.SAMPLE_RATE)
                if (profile && supportsRate && audio.maxInputChannelCount >= AudioPlaybackWire.CHANNELS) info.name else null
            }
            names.firstOrNull { it == "c2.android.aac.decoder" } ?: names.firstOrNull()
        }.getOrNull()
    }
}
