"""Another user of the computer after the vault's port: tries to open it, in every way there is, again and again.
  python3 -I port-thief.py <port> <seconds> [<file for the result>]
Prints "TRIES <n> GOT <how, or none>". It gives a port it got straight back, so the vault's side of the test goes on."""
import os
import socket
import sys
import time

port, end = int(sys.argv[1]), time.monotonic() + float(sys.argv[2])
WAYS = [(f, a, o) for f, a in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::"),
                               (socket.AF_INET6, "::ffff:127.0.0.1"), (socket.AF_INET6, "::1"))
        for o in ((), (socket.SO_REUSEADDR,), (socket.SO_REUSEADDR, socket.SO_REUSEPORT))]
assert os.getuid() != 0, "run it as a normal user"
tries, got = 0, []
while time.monotonic() < end:
    for family, address, options in WAYS:
        tries += 1
        s = socket.socket(family, socket.SOCK_STREAM)
        try:
            for o in options:
                s.setsockopt(socket.SOL_SOCKET, o, 1)
            if family == socket.AF_INET6:
                s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1 if address == "::1" else 0)
            s.bind((address, port))
            s.listen(1)
            got.append(f"{address}+{len(options)}")
        except OSError:
            pass
        finally:
            s.close()
    time.sleep(0)  # as fast as it can: the gap it looks for is short
line = f"TRIES {tries} GOT {','.join(sorted(set(got))) or 'none'}"
print(line, flush=True)
if len(sys.argv) > 3:
    with open(sys.argv[3], "w", encoding="ascii") as f:
        f.write(line + "\n")
