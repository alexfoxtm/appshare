import base64
import hashlib
import socket
import sys


def read_exact(sock, count):
    data = bytearray()
    while len(data) < count:
        fragment = sock.recv(count - len(data))
        assert fragment
        data.extend(fragment)
    return data


listener = socket.socket(socket.AF_UNIX)
listener.bind(sys.argv[1])
listener.listen()
listener.settimeout(5)
wrong_peer, _ = listener.accept()
assert wrong_peer.recv(1) == b""
wrong_peer.close()

with listener.accept()[0] as conn:
    conn.settimeout(5)
    request = bytearray()
    while not request.endswith(b"\r\n\r\n"):
        request.extend(read_exact(conn, 1))
    headers = dict(line.split(b": ", 1) for line in bytes(request).splitlines()[1:-1])
    assert headers[b"x-iterm2-cookie"] == b"fixture-cookie"
    assert headers[b"x-iterm2-disable-auth-ui"] == b"true"
    digest = hashlib.sha1(
        headers[b"Sec-WebSocket-Key"] + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    ).digest()
    conn.sendall(
        b"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
        b"Sec-WebSocket-Protocol: api.iterm2.com\r\nSec-WebSocket-Accept: "
        + base64.b64encode(digest)
        + b"\r\n\r\n"
    )

    for terminal_text in ("é العربية 👩🏾‍💻 ; % \" \\".encode(), b"\r", b"\x02%", b'\x02"', b"\x02o", b"after field", b" "):
        header = read_exact(conn, 2)
        assert header[0] == 0x82 and header[1] & 0x80
        mask = read_exact(conn, 4)
        message = bytes(
            value ^ mask[index % 4]
            for index, value in enumerate(read_exact(conn, header[1] & 0x7F))
        )
        assert message[0:2] == b"\x0a\x24"
        assert message[2:38] == b"1AEDF04A-8D42-4325-A47B-D311F515C559"
        assert message[38:] == bytes([0x12, len(terminal_text)]) + terminal_text + b"\x18\x01"
        conn.sendall(bytes([0x82, len(message)]) + message)
    assert conn.recv(1) == b""  # revocation withheld the next payload
