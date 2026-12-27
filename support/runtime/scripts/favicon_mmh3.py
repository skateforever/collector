#!/usr/bin/env python3
"""favicon_mmh3.py — Shodan-style favicon hash (mmh3 of the base64 of the
icon bytes, base64.encodebytes line wrapping included).

Usage: favicon_mmh3.py <file>    (or "-" / no arg to read bytes from stdin)
Prints the signed 32-bit MurmurHash3 (x86_32) of the base64 text, the same
value Shodan exposes as http.favicon.hash and FOFA as icon_hash.
Stdlib only (struct, base64).
"""
import base64
import struct
import sys


def _rotl32(x, r):
    return ((x << r) | (x >> (32 - r))) & 0xFFFFFFFF


def mmh3_32(data, seed=0):
    c1 = 0xCC9E2D51
    c2 = 0x1B873593
    h1 = seed & 0xFFFFFFFF
    n = len(data)
    nblocks = n // 4
    for i in range(nblocks):
        k1 = struct.unpack_from("<I", data, i * 4)[0]
        k1 = (k1 * c1) & 0xFFFFFFFF
        k1 = _rotl32(k1, 15)
        k1 = (k1 * c2) & 0xFFFFFFFF
        h1 ^= k1
        h1 = _rotl32(h1, 13)
        h1 = (h1 * 5 + 0xE6546B64) & 0xFFFFFFFF
    tail = data[nblocks * 4:]
    k1 = 0
    if len(tail) >= 3:
        k1 ^= tail[2] << 16
    if len(tail) >= 2:
        k1 ^= tail[1] << 8
    if len(tail) >= 1:
        k1 ^= tail[0]
        k1 = (k1 * c1) & 0xFFFFFFFF
        k1 = _rotl32(k1, 15)
        k1 = (k1 * c2) & 0xFFFFFFFF
        h1 ^= k1
    h1 ^= n
    h1 ^= h1 >> 16
    h1 = (h1 * 0x85EBCA6B) & 0xFFFFFFFF
    h1 ^= h1 >> 13
    h1 = (h1 * 0xC2B2AE35) & 0xFFFFFFFF
    h1 ^= h1 >> 16
    if h1 & 0x80000000:
        return h1 - 0x100000000
    return h1


def main():
    if len(sys.argv) > 1 and sys.argv[1] not in ("-", ""):
        with open(sys.argv[1], "rb") as fh:
            raw = fh.read()
    else:
        raw = sys.stdin.buffer.read()
    if not raw:
        return 1
    b64 = base64.encodebytes(raw)
    print(mmh3_32(b64))
    return 0


if __name__ == "__main__":
    sys.exit(main())
