package expo.modules.appsharemirror

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import java.nio.ByteBuffer
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

internal interface MirrorAudioDevice {
  fun permitted(): Boolean
  fun acquire(interrupted: () -> Unit): AutoCloseable
  suspend fun play(
    scope: String, id: String, data: ReceiveChannel<ByteArray>, current: () -> Boolean,
  )
  suspend fun record(current: () -> Boolean, send: suspend (ByteArray, Double) -> Unit)
}

/**
 * The voice path for a call, with echo and noise suppression when the device
 * offers them. A device that offers neither gets the plain microphone.
 */
internal fun captureSource(echoCancel: Boolean, noiseSuppress: Boolean): Int =
  if (echoCancel && noiseSuppress) MediaRecorder.AudioSource.VOICE_COMMUNICATION
  else MediaRecorder.AudioSource.MIC

/** App-local audio only. No changes to device mode, volume, routing or default input. */
internal class AndroidMirrorAudio(private val context: Context) : MirrorAudioDevice {
  private val attributes by lazy {
    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
      .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
  }

  override fun permitted() =
    context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

  override fun acquire(interrupted: () -> Unit): AutoCloseable {
    val manager = requireNotNull(context.getSystemService(AudioManager::class.java))
    val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
      .setAudioAttributes(attributes).setWillPauseWhenDucked(true)
      .setOnAudioFocusChangeListener { if (it < 0) interrupted() }.build()
    check(manager.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
    return AutoCloseable { manager.abandonAudioFocusRequest(focus) }
  }

  override suspend fun record(current: () -> Boolean, send: suspend (ByteArray, Double) -> Unit) {
    val rate = MirrorAudioWire.SAMPLE_RATE
    val mono = AudioFormat.CHANNEL_IN_MONO
    val encoding = AudioFormat.ENCODING_PCM_16BIT
    val chunk = ByteArray(2 * MirrorAudioWire.PACKET_BYTES)
    val minimum = AudioRecord.getMinBufferSize(rate, mono, encoding)
    check(minimum > 0 && current() && permitted())
    val source = captureSource(AcousticEchoCanceler.isAvailable(), NoiseSuppressor.isAvailable())
    val recorder = AudioRecord.Builder().setAudioSource(source)
      .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setEncoding(encoding).setChannelMask(mono).build())
      .setBufferSizeInBytes(maxOf(minimum, 4 * chunk.size)).build()
    var echoCancel: AcousticEchoCanceler? = null
    var noiseSuppress: NoiseSuppressor? = null
    try {
      check(recorder.state == AudioRecord.STATE_INITIALIZED && current() && permitted())
      recorder.startRecording()
      check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING)
      // The effects belong to the voice path; the plain mic fallback is left
      // unprocessed rather than filtered behind the device's back.
      if (source == MediaRecorder.AudioSource.VOICE_COMMUNICATION) {
        echoCancel = runCatching {
          AcousticEchoCanceler.create(recorder.audioSessionId)?.apply { setEnabled(true) }
        }.getOrNull()
        noiseSuppress = runCatching {
          NoiseSuppressor.create(recorder.audioSessionId)?.apply { setEnabled(true) }
        }.getOrNull()
      }
      var read = 0
      while (currentCoroutineContext().isActive && current()) {
        check(permitted() && recorder.activeRecordingConfiguration?.isClientSilenced != true)
        val n = recorder.read(chunk, read, chunk.size - read, AudioRecord.READ_NON_BLOCKING)
        check(n >= 0)
        read += n
        if (read == chunk.size) {
          if (!current() || !permitted()) return
          send(chunk, (System.currentTimeMillis() - 20) / 1000.0)
          read = 0
        } else delay(5)
      }
    } finally {
      runCatching { echoCancel?.release() }
      runCatching { noiseSuppress?.release() }
      runCatching { recorder.stop() }
      recorder.release()
    }
  }

  override suspend fun play(scope: String, id: String, data: ReceiveChannel<ByteArray>, current: () -> Boolean) {
    // A route that goes away (headphones unplugged, Bluetooth lost) would otherwise
    // move the Mac's sound to the speaker. The system says so with
    // ACTION_AUDIO_BECOMING_NOISY, and a media app's answer is to end playback:
    // cancelling the channel retires this exact subscription in the worker below.
    val routeGone = object : BroadcastReceiver() {
      override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) data.cancel()
      }
    }
    context.registerReceiver(routeGone, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
    var format: MirrorAudioWire.SoundFormat? = null
    var decoder: EldPlayback? = null
    var next = 0
    try {
      for (payload in data) {
        if (!current()) return
        if (payload.firstOrNull()?.toInt() == 1) {
          // A format of another subscription or grant returns null: leave the one
          // playing untouched. This subscription's unusable format throws, and the
          // worker ends the subscription rather than staying on in silence.
          val next = MirrorAudioWire.soundFormat(payload, scope, id) ?: continue
          decoder?.close()
          decoder = null
          format = next
          continue
        }
        val active = format ?: continue
        val packets = MirrorAudioWire.soundPackets(payload)
        if (packets.epoch != active.epoch) continue
        if (decoder == null || packets.start || next != packets.sequence) {
          decoder?.close()
          decoder = null
          decoder = EldPlayback(active, attributes, if (packets.start) active.priming else active.frames)
        }
        for (frame in packets.packets) {
          if (!current() || !currentCoroutineContext().isActive) return
          decoder.decode(frame, current)
        }
        next = packets.sequence + packets.packets.size
      }
    } finally {
      runCatching { context.unregisterReceiver(routeGone) }
      decoder?.close()
    }
  }
}

/** A fresh codec and track per uninterrupted AAC-ELD segment, confined to the playback worker. */
private class EldPlayback(
  private val format: MirrorAudioWire.SoundFormat, attributes: AudioAttributes, private var skip: Int,
) : AutoCloseable {
  private val codec: MediaCodec
  private val track: AudioTrack
  private val info = MediaCodec.BufferInfo()
  private var samples = 0L

  init {
    val rate = MirrorAudioWire.SAMPLE_RATE
    val encoding = AudioFormat.ENCODING_PCM_16BIT
    val stereo = AudioFormat.CHANNEL_OUT_STEREO
    val config = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, 2).apply {
      setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectELD)
      setInteger(MediaFormat.KEY_PCM_ENCODING, encoding)
      setByteBuffer("csd-0", ByteBuffer.wrap(format.config))
    }
    val codecs = MediaCodecList(MediaCodecList.REGULAR_CODECS)
    val name = requireNotNull(codecs.codecInfos.firstOrNull { info ->
      !info.isEncoder && MediaFormat.MIMETYPE_AUDIO_AAC in info.supportedTypes &&
        info.getCapabilitiesForType(MediaFormat.MIMETYPE_AUDIO_AAC).let { caps ->
          caps.profileLevels.any { it.profile == MediaCodecInfo.CodecProfileLevel.AACObjectELD } &&
            caps.audioCapabilities?.isSampleRateSupported(rate) == true && caps.isFormatSupported(config)
        }
    }?.name)
    codec = MediaCodec.createByCodecName(name)
    try {
      codec.configure(config, null, null, 0)
      codec.start()
      val minimum = AudioTrack.getMinBufferSize(rate, stereo, encoding)
      check(minimum > 0)
      track = AudioTrack.Builder().setAudioAttributes(attributes)
        .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setChannelMask(stereo).setEncoding(encoding).build())
        .setBufferSizeInBytes(maxOf(minimum, 4 * format.frames * 4)).build()
    } catch (failure: Exception) {
      codec.release()
      throw failure
    }
  }

  fun decode(packet: ByteArray, current: () -> Boolean) {
    val slot = codec.dequeueInputBuffer(10_000)
    check(slot >= 0)
    requireNotNull(codec.getInputBuffer(slot)).apply { clear(); put(packet) }
    codec.queueInputBuffer(slot, 0, packet.size, samples * 1_000_000 / MirrorAudioWire.SAMPLE_RATE, 0)
    samples += format.frames
    var wait = 5_000L
    while (current()) {
      val index = codec.dequeueOutputBuffer(info, wait)
      wait = 0L
      if (index == MediaCodec.INFO_TRY_AGAIN_LATER) return
      if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
        val out = codec.outputFormat
        check(out.getInteger(MediaFormat.KEY_SAMPLE_RATE) == MirrorAudioWire.SAMPLE_RATE &&
          out.getInteger(MediaFormat.KEY_CHANNEL_COUNT) == 2 &&
          out.getInteger(MediaFormat.KEY_PCM_ENCODING, 2) == AudioFormat.ENCODING_PCM_16BIT)
      }
      if (index < 0) continue
      try {
        if (info.size == 0 || info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) continue
        val pcm = requireNotNull(codec.getOutputBuffer(index))
        val drop = minOf(info.size / 4, skip)
        skip -= drop
        pcm.limit(info.offset + info.size)
        pcm.position(info.offset + drop * 4)
        if (pcm.hasRemaining() && current()) {
          if (track.playState != AudioTrack.PLAYSTATE_PLAYING) track.play()
          val size = pcm.remaining()
          check(track.write(pcm, size, AudioTrack.WRITE_BLOCKING) == size)
        }
      } finally {
        codec.releaseOutputBuffer(index, false)
      }
    }
  }

  override fun close() {
    runCatching { track.pause(); track.flush() }
    track.release()
    codec.release()
  }
}
