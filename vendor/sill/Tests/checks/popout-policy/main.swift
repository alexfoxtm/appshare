import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

// PopOutRequests: the source is a label here, standing for the picture of one viewer.
typealias Asks = PopOutRequests<String>
let window = Asks.claimWindow
check(Asks.claimWindow == 5, "the claim window is five seconds")

var r = Asks()
check(!r.hasPending(now: 0), "no ask waiting: a fresh window is an ordinary viewer")
check(r.claim(id: nil, now: 0) == nil, "no id claims nothing")
check(r.claim(id: 1, now: 0) == nil, "an unknown id claims nothing")
let a = r.request(source: "A", now: 10)
check(r.hasPending(now: 10.1), "an ask waits for its window")
check(r.claim(id: a, now: 10.5) == "A", "the window with the ask's id gets its picture")
check(r.claim(id: a, now: 10.6) == nil, "an ask answers one window once")
check(!r.hasPending(now: 10.6), "answered: nothing waits")

// The review's repro: A, then B within five seconds, then A's window first.
r = Asks()
let ra = r.request(source: "A", now: 100)
let rb = r.request(source: "B", now: 102)
check(ra != rb, "ids differ")
check(r.hasPending(now: 102.5), "both wait")
check(r.claim(id: ra, now: 103) == "A", "A's window, first, keeps A's picture, not B's")
check(r.claim(id: rb, now: 103.5) == "B", "B's window, next, still gets B's picture")
check(r.claim(id: ra, now: 104) == nil && r.claim(id: rb, now: 104) == nil, "neither answers twice")

// B's window first: the same.
r = Asks()
let sa = r.request(source: "A", now: 200)
let sb = r.request(source: "B", now: 201)
check(r.claim(id: sb, now: 202) == "B", "B's window first gets B's picture")
check(r.claim(id: sa, now: 202.5) == "A", "A's window after it still gets A's picture")

// A system New Window while A waits carries no id: it takes no claim.
r = Asks()
let na = r.request(source: "A", now: 300)
check(r.hasPending(now: 300.5), "the New Window sees an ask waiting, so it waits to be told")
check(r.claim(id: nil, now: 300.6) == nil, "the New Window's activation names no ask: nothing claimed")
check(r.hasPending(now: 300.7), "A's ask is still waiting")
check(r.claim(id: na, now: 301) == "A", "A's window still gets A's picture after the New Window")

// An id that is not an ask, even next to a real one, claims nothing and ends nothing.
check(r.claim(id: 999, now: 301.5) == nil, "a made-up id claims nothing")
r = Asks()
let ua = r.request(source: "A", now: 400)
check(r.claim(id: ua &+ 1, now: 400.5) == nil, "the next id is not A's")
check(r.claim(id: ua, now: 401) == "A", "A's ask survives another id's attempt")

// Time and failure end one ask each.
r = Asks()
let la = r.request(source: "A", now: 500)
let lb = r.request(source: "B", now: 504)
check(r.claim(id: la, now: 500 + window + 0.01) == nil, "a late window does not claim")
check(r.claim(id: lb, now: 505) == "B", "B, in time, still claims after A ran out")
let fa = r.request(source: "A", now: 600)
let fb = r.request(source: "B", now: 601)
r.failed(fa)
check(r.claim(id: fa, now: 601.5) == nil, "a failed ask ends")
check(r.claim(id: fb, now: 601.5) == "B", "an earlier ask's failure never ends a later ask")
r = Asks()
let ea = r.request(source: "A", now: 700)
check(r.hasPending(now: 700 + window) , "an ask waits to exactly the window's edge")
check(r.claim(id: ea, now: 700 + window) == "A", "claim at exactly the window edge")
let wa = r.request(source: "A", now: 800)
check(r.claim(id: wa, now: 799) == nil, "a clock going back never claims")
let xa = r.request(source: "A", now: 900)
check(!r.hasPending(now: 900 + window + 0.01), "an ask that ran out is not waiting")
_ = xa
r = Asks()
let za = r.request(source: "A", now: 950)
check(r.claim(id: za, now: 950) == "A", "a claim at the ask's own instant is in time")
r = Asks()
let oa = r.request(source: "A", now: 1000)
let nb = r.request(source: "B", now: 1000 + window + 1)
check(r.claim(id: oa, now: 1000.5) == nil, "an ask that ran out before the next ask stays ended")
check(r.claim(id: nb, now: 1000 + window + 1.5) == "B", "the next ask still claims")

// The root's start.
check(PopOutRootStart.of(askWaiting: false) == .viewer, "no ask waiting: a viewer at once")
check(PopOutRootStart.of(askWaiting: true) == .undecided, "an ask waiting: undecided until told")

// PopOutShown
check(PopOutShown.of(sourceLive: false, hasPicture: false) == .ended, "no session ends")
check(PopOutShown.of(sourceLive: false, hasPicture: true) == .ended, "no session ends even with an old picture")
check(PopOutShown.of(sourceLive: true, hasPicture: false) == .waiting, "session without picture waits")
check(PopOutShown.of(sourceLive: true, hasPicture: true) == .picture, "session with picture shows it")

// PopOutFrames
final class Buf {}
let x = Buf(), y = Buf()
check(!PopOutFrames.isNew(nil as Buf?, after: nil), "nothing is never new")
check(!PopOutFrames.isNew(nil, after: x), "nothing after a picture is not new")
check(PopOutFrames.isNew(x, after: nil), "first picture is new")
check(!PopOutFrames.isNew(x, after: x), "same picture is not new")
check(PopOutFrames.isNew(y, after: x), "different buffer is new")

print(failures == 0 ? "popout-policy: all passed" : "popout-policy: \(failures) failed")
exit(failures == 0 ? 0 : 1)
