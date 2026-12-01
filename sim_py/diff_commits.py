#!/usr/bin/env python3
"""Compare Golden Model commit log and memory dump against RTL output."""

import argparse
import sys
from pathlib import Path


def compare_logs(golden_path: Path, rtl_path: Path) -> bool:
    g_lines = golden_path.read_text(encoding="utf-8").splitlines()
    r_lines = rtl_path.read_text(encoding="utf-8").splitlines()

    min_len = min(len(g_lines), len(r_lines))
    for i in range(min_len):
        if g_lines[i] != r_lines[i]:
            print(f"[FAIL] Commit log mismatch at line {i + 1}:")
            print(f"  Golden: {g_lines[i]}")
            print(f"  RTL   : {r_lines[i]}")
            return False

    if len(g_lines) != len(r_lines):
        print(f"[FAIL] Commit log length mismatch: Golden={len(g_lines)}, RTL={len(r_lines)}")
        if len(g_lines) > min_len:
            print(f"  Next Golden: {g_lines[min_len]}")
        if len(r_lines) > min_len:
            print(f"  Next RTL   : {r_lines[min_len]}")
        return False

    print(f"[PASS] Commit logs match exactly ({len(g_lines)} instructions).")
    return True


def compare_dumps(golden_dump: Path, rtl_dump: Path) -> bool:
    g_bytes = golden_dump.read_bytes()
    r_bytes = rtl_dump.read_bytes()
    if len(g_bytes) != len(r_bytes):
        print(f"[FAIL] DMEM dump size mismatch: Golden={len(g_bytes)}, RTL={len(r_bytes)}")
        return False

    for i, (gb, rb) in enumerate(zip(g_bytes, r_bytes)):
        if gb != rb:
            word_idx = i & ~0x3
            print(f"[FAIL] DMEM dump mismatch at offset 0x{i:04x} (addr 0x{0x80000000 + i:08x}):")
            print(f"  Golden byte: 0x{gb:02x} (word 0x{int.from_bytes(g_bytes[word_idx:word_idx+4], 'little'):08x})")
            print(f"  RTL    byte: 0x{rb:02x} (word 0x{int.from_bytes(r_bytes[word_idx:word_idx+4], 'little'):08x})")
            return False

    print(f"[PASS] DMEM dumps match exactly ({len(g_bytes)} bytes).")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description="Diff Golden Model vs RTL logs and dumps")
    parser.add_argument("golden_log", type=Path)
    parser.add_argument("rtl_log", type=Path)
    parser.add_argument("--dump-golden", type=Path, default=None)
    parser.add_argument("--dump-rtl", type=Path, default=None)
    args = parser.parse_args()

    ok = compare_logs(args.golden_log, args.rtl_log)
    if args.dump_golden is not None and args.dump_rtl is not None:
        ok = compare_dumps(args.dump_golden, args.dump_rtl) and ok

    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
