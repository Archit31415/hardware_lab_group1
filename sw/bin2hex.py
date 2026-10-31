#!/usr/bin/env python3
"""Convert a flat little-endian binary into a $readmemh image (one 32-bit word per line),
zero-padded to the instruction BRAM size (default 4096 words = 16 KiB)."""
import sys

def main():
    if len(sys.argv) not in (3, 4):
        sys.exit("usage: bin2hex.py <in.bin> <out.hex> [words]")
    words = int(sys.argv[3]) if len(sys.argv) == 4 else 4096
    data = open(sys.argv[1], "rb").read()
    if len(data) > words * 4:
        sys.exit("bin2hex.py: image is %d bytes, memory is only %d bytes" % (len(data), words * 4))
    data += b"\x00" * (words * 4 - len(data))
    with open(sys.argv[2], "w") as f:
        for i in range(0, len(data), 4):
            f.write("%08x\n" % int.from_bytes(data[i:i + 4], "little"))

if __name__ == "__main__":
    main()
