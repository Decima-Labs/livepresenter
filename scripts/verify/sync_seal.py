#!/usr/bin/env python3
"""Writes a shared library's record as another LivePresenter would, sealed with the key in a scratch home's sync.json.

usage: sync_seal.py <home> <out file> < record.json
"""
import hashlib
import hmac
import json
import os
import struct
import sys


def rounds(key: bytes, block: bytes) -> tuple[list[int], list[int]]:
    start = list(struct.unpack("<16I", b"expand 32-byte k" + key + block))
    x = start[:]
    diagonals = [(0, 5, 10, 15), (1, 6, 11, 12), (2, 7, 8, 13), (3, 4, 9, 14)]
    for a, b, c, d in ([(n, n + 4, n + 8, n + 12) for n in range(4)] + diagonals) * 10:
        for p, q, r, turn in ((a, b, d, 16), (c, d, b, 12), (a, b, d, 8), (c, d, b, 7)):
            x[p] = (x[p] + x[q]) % 2**32
            x[r] ^= x[p]
            x[r] = (x[r] << turn | x[r] >> (32 - turn)) % 2**32
    return start, x


def stream(key: bytes, nonce: bytes, count: int) -> bytes:
    start, x = rounds(key, struct.pack("<I", count) + nonce)
    return struct.pack("<16I", *((a + b) % 2**32 for a, b in zip(start, x)))


def seal(key: bytes, nonce: bytes, plain: bytes) -> bytes:
    """XChaCha20-Poly1305 with no associated data."""
    mixed = rounds(key, nonce[:16])[1]
    key, nonce = struct.pack("<8I", *mixed[:4], *mixed[12:]), bytes(4) + nonce[16:]
    pad = b"".join(stream(key, nonce, 1 + n) for n in range(len(plain) // 64 + 1))
    sealed = bytes(a ^ b for a, b in zip(plain, pad))
    once = stream(key, nonce, 0)
    r = int.from_bytes(once[:16], "little") & 0x0FFFFFFC0FFFFFFC0FFFFFFC0FFFFFFF
    tag = 0
    whole = sealed + bytes(-len(sealed) % 16) + struct.pack("<QQ", 0, len(sealed))
    for at in range(0, len(whole), 16):
        tag = (tag + int.from_bytes(whole[at : at + 16] + b"\1", "little")) * r % (2**130 - 5)
    return sealed + ((tag + int.from_bytes(once[16:32], "little")) % 2**128).to_bytes(16, "little")


with open(os.path.join(sys.argv[1], "sync.json")) as file:
    shared = bytes.fromhex(json.load(file)["key"])
data_key = hmac.new(shared, b"livepresenter sync v1 data", hashlib.sha256).digest()
fresh = os.urandom(24)
with open(sys.argv[2], "wb") as out:
    out.write(b"\1" + fresh + seal(data_key, fresh, sys.stdin.buffer.read()))
