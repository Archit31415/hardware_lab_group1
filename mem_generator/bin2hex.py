#!/usr/bin/env python3
"""
bin2hex.py - split a linked RV32 ELF into the two BRAM images of the SoC.

    python3 bin2hex.py <program.elf> <out_dir>

writes
    <out_dir>/imem.hex   instruction BRAM, base 0x0000_0000
    <out_dir>/dmem.hex   data BRAM,        base 0x1000_0000

Each file holds exactly 4096 lines (16 KiB) of one 32-bit little-endian word
in hex, the format $readmemh expects for a [31:0] mem[0:4095] array, both in
simulation and in Vivado synthesis (BRAM initial contents of the bitstream).
Every PT_LOAD segment of the ELF is placed at its physical (load) address;
the parts of a segment beyond its file size (.bss) and unused words are 0
(dmem) or NOP (imem).
"""
import os
import struct
import sys

WORDS = 4096                            # 16 KiB per BRAM
REGIONS = {
    "imem": (0x00000000, WORDS * 4, 0x00000013),   # fill: addi x0, x0, 0
    "dmem": (0x10000000, WORDS * 4, 0x00000000),
}
PT_LOAD = 1


def load_segments(path):
    with open(path, "rb") as fh:
        elf = fh.read()
    if elf[:4] != b"\x7fELF":
        sys.exit(f"{path}: not an ELF file")
    if elf[4] != 1 or elf[5] != 1:
        sys.exit(f"{path}: expected a 32-bit little-endian ELF (rv32)")
    (e_phoff,) = struct.unpack_from("<I", elf, 0x1C)
    e_phentsize, e_phnum = struct.unpack_from("<HH", elf, 0x2A)
    segs = []
    for i in range(e_phnum):
        p_type, p_offset, _vaddr, p_paddr, p_filesz, _memsz, _flags, _align = \
            struct.unpack_from("<IIIIIIII", elf, e_phoff + i * e_phentsize)
        if p_type == PT_LOAD and p_filesz > 0:
            segs.append((p_paddr, elf[p_offset:p_offset + p_filesz]))
    return segs


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: bin2hex.py <program.elf> <out_dir>")
    elf_path, out_dir = sys.argv[1], sys.argv[2]
    images = {name: bytearray(struct.pack("<I", fill) * WORDS)
              for name, (_, _, fill) in REGIONS.items()}
    used = {name: 0 for name in REGIONS}

    for addr, data in load_segments(elf_path):
        for name, (base, size, _) in REGIONS.items():
            if base <= addr < base + size:
                off = addr - base
                if off + len(data) > size:
                    sys.exit(f"segment at 0x{addr:08x} ({len(data)} bytes) overflows {name}")
                images[name][off:off + len(data)] = data
                used[name] = max(used[name], off + len(data))
                break
        else:
            sys.exit(f"segment at 0x{addr:08x} is outside the instruction / data BRAM")

    os.makedirs(out_dir, exist_ok=True)
    for name, img in images.items():
        with open(os.path.join(out_dir, f"{name}.hex"), "w") as fh:
            for w in range(WORDS):
                fh.write("%08x\n" % struct.unpack_from("<I", img, w * 4)[0])
    print(f"{os.path.basename(elf_path)}: imem {used['imem']} B, dmem {used['dmem']} B "
          f"(preloaded) -> {out_dir}/imem.hex, {out_dir}/dmem.hex")


if __name__ == "__main__":
    main()
