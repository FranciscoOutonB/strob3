#!/usr/bin/env python3
"""Imita el plugin R3NE Bands: 9 floats OSC a 60 Hz y un kick cada 0.5 s.

    python3 scripts/fake_bands.py 127.0.0.1 8000

No lo mandes al 9000: ahí escucha R3NE.
"""
import math, socket, struct, sys, time

host, port = sys.argv[1], int(sys.argv[2])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
def pad(b): return b + b"\0" * (4 - len(b) % 4)
def msg(addr, v): return pad(addr.encode()) + pad(b",f") + struct.pack(">f", v)
names = [f"Band{i}" for i in range(1, 8)] + ["Level"]
t0 = time.time()
while True:
    t = time.time() - t0
    for i, n in enumerate(names):
        s.sendto(msg(f"/{n}/value", 0.5 + 0.5 * math.sin(t * (1 + i * 0.7))), (host, port))
    s.sendto(msg("/Kick/value", max(0.0, 1 - (t % 0.5) / 0.15)), (host, port))
    time.sleep(1 / 60)
