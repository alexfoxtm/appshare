#!/usr/bin/env python3
"""The typed code's PAKE, as PairingPAKE (Swift) does it: X25519 (RFC 7748), a CPace-style
generator from the six digits and both TLS fingerprints (mapped onto Curve25519 with Elligator2,
so it is never a twist point), and the two confirmations. Pure Python, used by sillclient.py and
checked against the Swift vectors.

    python3 Scripts/pake.py             # the vectors, the RFC 7748 case, a relay, 1000 codes
    python3 Scripts/pake.py --million   # the same, with all 10^6 codes for the distinguisher
"""
import hashlib
import hmac
import os

P = 2 ** 255 - 19
LABEL = b"appshare-pair-pake-v1"


def x25519(k, u):
    """RFC 7748 X25519: scalar k (clamped here) times the u-coordinate u."""
    k = bytearray(k)
    k[0] &= 248
    k[31] &= 127
    k[31] |= 64
    n = int.from_bytes(k, "little")
    x1 = int.from_bytes(u, "little") & ((1 << 255) - 1)
    x2, z2, x3, z3, swap = 1, 0, x1, 1, 0
    for t in reversed(range(255)):
        kt = (n >> t) & 1
        swap ^= kt
        if swap:
            x2, x3 = x3, x2
            z2, z3 = z3, z2
        swap = kt
        a = (x2 + z2) % P
        aa = a * a % P
        b = (x2 - z2) % P
        bb = b * b % P
        e = (aa - bb) % P
        c = (x3 + z3) % P
        d = (x3 - z3) % P
        da = d * a % P
        cb = c * b % P
        x3 = (da + cb) ** 2 % P
        z3 = x1 * (da - cb) ** 2 % P
        x2 = aa * bb % P
        z2 = e * (aa + 121665 * e) % P
    if swap:
        x2, x3 = x3, x2
        z2, z3 = z3, z2
    return (x2 * pow(z2, P - 2, P) % P).to_bytes(32, "little")


def _p(n):
    return int(n).to_bytes(32, "little")


# Curve25519: y^2 = x^3 + A x^2 + x. Elligator2 maps a field element onto it
# (RFC 9380's map_to_curve_elligator2 for curve25519: A = 486662, Z = 2), so a hash
# always becomes a curve point and never a point of the quadratic twist.
ELLIGATOR_A = 486662
ELLIGATOR_Z = 2


def _is_square(e):
    """Whether e is a square mod P (0 counts as one)."""
    if e == 0:
        return True
    return pow(e, (P - 1) // 2, P) == 1


def elligator2(h32):
    """A curve point's u-coordinate from 32 bytes: on the curve, never the twist."""
    r = int.from_bytes(h32, "little") % P
    w = ELLIGATOR_Z * r * r % P
    d = (1 + w) % P
    u = 0 if d == 0 else (-ELLIGATOR_A * pow(d, P - 2, P)) % P
    e = (u * u * u + ELLIGATOR_A * u * u + u) % P
    x = u if _is_square(e) else (-u - ELLIGATOR_A) % P
    return x.to_bytes(32, "little")


def on_curve(u):
    """Whether the u-coordinate (32 bytes) is a point of Curve25519, not its twist."""
    x = int.from_bytes(u, "little")
    e = (x * x * x + ELLIGATOR_A * x * x + x) % P
    return _is_square(e)


# X25519's small-order u-coordinates (libsodium's blacklist).
LOW_ORDER = {
    bytes(32), b"\x01" + bytes(31),
    bytes.fromhex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800"),
    bytes.fromhex("5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157"),
    _p(P - 1), _p(P), _p(P + 1),
}


def hkdf(ikm, salt, info, length=32):
    prk = hmac.new(salt, ikm, hashlib.sha256).digest()
    out, t, i = b"", b"", 1
    while len(out) < length:
        t = hmac.new(prk, t + info + bytes([i]), hashlib.sha256).digest()
        out += t
        i += 1
    return out[:length]


def generator(code, fp_dev, fp_mac):
    if len(code) != 6 or not code.isdigit():
        return None
    counter = 0
    while counter < 256:
        material = LABEL + b"\0" + code.encode() + b"\0" + fp_dev + fp_mac + bytes([counter])
        h = bytearray(hashlib.sha256(material).digest())
        h[31] &= 0x7F
        g = elligator2(bytes(h))
        if g not in LOW_ORDER:
            return g
        counter += 1
    return None


def transcript(fp_dev, fp_mac, device_message, mac_message):
    return LABEL + b"\0" + fp_dev + fp_mac + device_message + mac_message


def keys(shared, tr):
    digest = hashlib.sha256(tr).digest()
    prk = hkdf(shared, digest, LABEL + b" keys")
    return hmac.new(prk, b"device" + digest, hashlib.sha256).digest(), \
        hmac.new(prk, b"mac" + digest, hashlib.sha256).digest()


def compare_code(mac_proof):
    d = hashlib.sha256(b"appshare-pair-v1 compare\0" + mac_proof).digest()
    return "%06d" % (int.from_bytes(d[:4], "big") % 1_000_000)


class DeviceStart:
    def __init__(self, code, fp_dev, fp_mac):
        self.fp_dev, self.fp_mac = fp_dev, fp_mac
        self.scalar = os.urandom(32)
        g = generator(code, fp_dev, fp_mac)
        self.message = x25519(self.scalar, g)


def device_finish(start, mac_message):
    shared = x25519(start.scalar, mac_message)
    if shared == bytes(32):
        return None
    tr = transcript(start.fp_dev, start.fp_mac, start.message, mac_message)
    dev, mac = keys(shared, tr)
    return dev, mac, compare_code(mac)


def mac_answer(code, fp_dev, fp_mac, device_message):
    g = generator(code, fp_dev, fp_mac)
    scalar = os.urandom(32)
    message = x25519(scalar, g)
    shared = x25519(scalar, device_message)
    if shared == bytes(32):
        return None
    tr = transcript(fp_dev, fp_mac, device_message, message)
    dev, mac = keys(shared, tr)
    return message, mac, compare_code(mac), dev


def _hex(b):
    return b.hex()


def _bytes(s):
    return bytes.fromhex(s)


def _no_narrowing(count=1000):
    """A distinguisher on the Mac's answer (is it a curve point or a twist point?)
    must not narrow the million codes. The answer is a multiple of the real code's
    generator, so it shows that generator's side; a candidate survives when its own
    generator shows the same side. Every generator is a curve point now, so every
    candidate survives, whichever code is right."""
    fp_dev = hashlib.sha256(b"device").digest()
    fp_mac = hashlib.sha256(b"mac").digest()
    start = DeviceStart("482913", fp_dev, fp_mac)
    answer = mac_answer("482913", fp_dev, fp_mac, start.message)
    assert answer is not None
    seen = on_curve(answer[0])
    survivors = 0
    for i in range(count):
        g = generator("%06d" % i, fp_dev, fp_mac)
        assert g is not None
        if on_curve(g) == seen:
            survivors += 1
    return survivors, count


def _selftest(million=False):
    # RFC 7748 §6.1.
    a = _bytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
    b = _bytes("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
    nine = b"\x09" + bytes(31)
    assert _hex(x25519(a, nine)) == "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
    assert _hex(x25519(a, _bytes("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"))) \
        == "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
    # The Swift check's vectors (Tests/checks/pairing-pake).
    fp_dev = hashlib.sha256(b"device").digest()
    fp_mac = hashlib.sha256(b"mac").digest()
    assert _hex(generator("482913", fp_dev, fp_mac)) == "b507ddfd96518a6664f74fc586016ed6893df2782a4d76090ce600b18df7c74b"
    assert on_curve(generator("482913", fp_dev, fp_mac))
    tr = transcript(fp_dev, fp_mac, bytes([0x11]) * 32, bytes([0x22]) * 32)
    dev, mac = keys(bytes(range(32)), tr)
    assert _hex(dev) == "59c19b73d581b49276315897ddf4becfb8e036bf3d887eac99082480c897a4e7"
    assert _hex(mac) == "836a58afa80f1b6e939fb1360cc60022f74c10d47329e39a31ce141ce259e979"
    assert compare_code(mac) == "590484"
    # A direct exchange agrees; a relay (different fingerprints on each leg) does not.
    s = DeviceStart("482913", fp_dev, fp_mac)
    m = mac_answer("482913", fp_dev, fp_mac, s.message)
    f = device_finish(s, m[0])
    assert f[1] == m[1] and f[0] == m[3] and f[2] == m[2]
    s = DeviceStart("482913", fp_dev, hashlib.sha256(b"relay").digest())
    m = mac_answer("482913", hashlib.sha256(b"relay2").digest(), fp_mac, s.message)
    f = device_finish(s, m[0])
    assert f[1] != m[1] and f[0] != m[3] and f[2] != m[2]
    # The answer's side narrows nothing: every one of the codes stays.
    kept, of = _no_narrowing(1_000_000 if million else 1_000)
    assert kept == of, f"the answer's side kept only {kept} of {of} codes"
    print("pake: ALL PASS")


if __name__ == "__main__":
    import sys
    _selftest(million="--million" in sys.argv)
