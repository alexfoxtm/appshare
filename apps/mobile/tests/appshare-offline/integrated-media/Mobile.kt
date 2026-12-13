package expo.modules.appsharemirror

import java.util.UUID
import expo.modules.appsharemirror.MirrorMicPolicy as Mic
import expo.modules.appsharemirror.MirrorMicPolicy.Event as In
import expo.modules.appsharemirror.MirrorMicPolicy.Effect as Request
import expo.modules.appsharemirror.MirrorSoundPolicy as Sound
import expo.modules.appsharemirror.MirrorSoundPolicy.Event as Playback
import expo.modules.appsharemirror.MirrorSoundPolicy.Effect as Output

private fun take(kind: String, count: Int = 1) = readln().split(' ').also {
  check(it.size == count && it.first() == kind)
}

fun main(args: Array<String>) {
  check(args.size == 3 && args[0] == "client" && args[2] == "Galaxy")
  val offered = take("offers", 8)
  val g = offered[1]
  val m = offered[2]
  val s = UUID.randomUUID().toString()
  val a = UUID.randomUUID().toString()
  val binding = MirrorAudioBinding(
    1, "preview", "22222222-2222-4222-8222-222222222222", "44444444-4444-4444-8444-444444444444", offered[3], 1, 1,
  )
  val app = Mic.ReceivingApp(offered[4], offered[5], offered[6], offered[7].toInt())
  var play = Sound.initial
  var record = Mic.initial
  fun audio(input: Playback): List<Output> = Sound.reduce(play, input).let { play = it.state; it.effects }
  fun mic(input: In): List<Request> = Mic.reduce(record, input).let { record = it.state; it.effects }
  audio(Playback.Bind(binding))
  audio(Playback.Offer(binding, g))
  check(audio(Playback.Listen(binding, g, s)) == listOf(Output.AcquirePlaybackFocus, Output.SendListen(g,s,true)))
  mic(In.Bind(binding))
  mic(In.Offer(binding,m,app))
  mic(In.PermissionChanged(Mic.Permission.NOT_DETERMINED))
  val req = mic(In.Share(binding, Mic.Offer(m,app),a,Mic.Availability.AVAILABLE,Mic.Permission.NOT_DETERMINED))
  val awaiting = requireNotNull(record.pending)
  check(req == listOf(Request.RequestMicrophonePermission(awaiting)))
  val decision = In.PermissionResult(awaiting, Mic.Permission.GRANTED, Mic.Availability.AVAILABLE)
  println("listen $g $s")
  if (args[1] == "cancel") {
    take("withdraw")
    check(mic(In.Offer(binding,null,null)).isEmpty())
    check(mic(decision).isEmpty() && record.pending == null && record.arm == null)
    println("silent")
  } else {
    take("allow")
    check(mic(decision) == listOf(Request.SendOffer(m,a)))
    println("offer $m $a")
    val idle = take("idle",3)
    check(mic(In.MacState(binding,idle[1],idle[2],false)).isEmpty() && !record.demand)
    println("silent")
    val use = take("use",3)
    check(mic(In.MacState(binding,use[1],use[2],true)) == listOf(Request.OpenCapture(m,a)))
    check(mic(In.Captured(m,a,1)) == listOf(Request.SendFormat(m,a,1)))
    check(record.admitsPacket(m,a,1))
    println("capture $m $a")
    take("emptyState")
    val withdrawn = Mic.reduce(record, In.MacState(binding,null,null,false))
    check(withdrawn.effects == listOf(Request.CloseCapture(m,a), Request.SendEnd(m,a), Request.ReleaseMicrophone))
    check(!withdrawn.state.admitsPacket(m,a,1))
    println("closed $m $a")
    take("endMic")
    check(mic(In.Stop(binding,a)) == listOf(Request.CloseCapture(m,a), Request.SendEnd(m,a), Request.ReleaseMicrophone))
    check(!record.admitsPacket(m,a,1) && mic(In.MacState(binding,m,a,true)).isEmpty())
    println("end $m $a")
  }
  take("endSound")
  check(audio(Playback.Stop(binding,s)) == listOf(Output.SendListen(g,s,false), Output.ReleasePlaybackFocus))
  check(play.listening == null && record.arm == null && record.pending == null)
  println("stop $g $s")
}
