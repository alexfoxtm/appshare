import Foundation

var checks = 0
var failures = 0
func check(_ condition: Bool, _ message: String) {
    checks += 1
    if !condition { failures += 1; print("FAIL: \(message)") }
}

// Unknown stays unknown: an unread property is never declared software.
check(EncoderIdentity(nil) == .unknown, "an unread identity is unknown")
check(EncoderIdentity(nil).label == "unknown", "an unread identity is never called software")
check(EncoderIdentity(nil).takesHardware(created: true), "unknown keeps the session's own answer")
check(!EncoderIdentity(nil).takesHardware(created: false), "no session is no hardware")

// Software fallback: VideoToolbox made a software session although hardware was required.
check(EncoderIdentity(false) == .software && EncoderIdentity(false).label == "software",
      "a measured software session is software")
check(!EncoderIdentity(false).takesHardware(created: true), "a measured software session is not counted as hardware")
check(!EncoderIdentity(false).takesHardware(created: false), "software identity without a session takes nothing")

// Hardware.
check(EncoderIdentity(true) == .hardware && EncoderIdentity(true).label == "hardware",
      "a measured hardware session is hardware")
check(EncoderIdentity(false).measured == false, "a software identity says false")
check(EncoderIdentity(true).measured == true, "a hardware identity says true")
check(EncoderIdentity(nil).measured == nil, "an unknown identity says nothing")
check(EncoderIdentity(true).takesHardware(created: true), "a created hardware session takes the size")
check(!EncoderIdentity(true).takesHardware(created: false), "hardware identity without a session takes nothing")

// The raw VideoToolbox property: only a successful read of a CFBoolean is an answer.
let yes: CFTypeRef? = kCFBooleanTrue
let no: CFTypeRef? = kCFBooleanFalse
check(EncoderIdentity.measured(yes, status: noErr) == .hardware, "a CFBoolean true is hardware")
check(EncoderIdentity.measured(no, status: noErr) == .software, "a CFBoolean false is software")
check(EncoderIdentity.measured(NSNumber(value: 1), status: noErr) == .unknown,
      "an arbitrary number is never read as hardware")
check(EncoderIdentity.measured(NSNumber(value: 0), status: noErr) == .unknown,
      "an arbitrary number is never read as software")
check(EncoderIdentity.measured(nil, status: noErr) == .unknown, "no value is unknown")
check(EncoderIdentity.measured(yes, status: -1) == .unknown,
      "a failed read is unknown even when the output value was filled in")
check(EncoderIdentity.measured(NSNumber(value: 1), status: -1) == .unknown,
      "a failed read of an arbitrary number is unknown too")
check(EncoderIdentity.measured(yes, status: noErr).measured == true
      && EncoderIdentity.measured(yes, status: -1).measured == nil,
      "only a measured answer carries a Bool")

print("encoder-identity: \(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
