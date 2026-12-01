#!/usr/bin/env python3
"""Python Golden Model for rv-simt (C1: Single-Cycle RV32I)."""

import argparse
import struct
import sys
from pathlib import Path
from elftools.elf.elffile import ELFFile

IMEM_BASE = 0x00000000
IMEM_SIZE = 64 * 1024
DMEM_BASE = 0x80000000
DMEM_SIZE = 64 * 1024


def sext(val: int, bits: int) -> int:
    sign_bit = 1 << (bits - 1)
    return (val & (sign_bit - 1)) - (val & sign_bit)


def u32(val: int) -> int:
    return val & 0xFFFFFFFF


def s32(val: int) -> int:
    return sext(val & 0xFFFFFFFF, 32)


class MemorySpace:
    def __init__(self) -> None:
        self.imem = bytearray(IMEM_SIZE)
        self.dmem = bytearray(DMEM_SIZE)

    def _resolve(self, addr: int, size: int) -> tuple[bytearray, int]:
        addr = u32(addr)
        if IMEM_BASE <= addr and addr + size <= IMEM_BASE + IMEM_SIZE:
            return self.imem, addr - IMEM_BASE
        if DMEM_BASE <= addr and addr + size <= DMEM_BASE + DMEM_SIZE:
            return self.dmem, addr - DMEM_BASE
        raise ValueError(f"Memory access out of bounds: 0x{addr:08x} (size={size})")

    def load_elf(self, elf_path: Path) -> int:
        with elf_path.open("rb") as f:
            elf = ELFFile(f)
            for seg in elf.iter_segments():
                if seg["p_type"] != "PT_LOAD":
                    continue
                vaddr = seg["p_vaddr"]
                filesz = seg["p_filesz"]
                memsz = seg["p_memsz"]
                if memsz == 0:
                    continue
                buf, offset = self._resolve(vaddr, memsz)
                data = seg.data()
                buf[offset : offset + filesz] = data[:filesz]
                if memsz > filesz:
                    buf[offset + filesz : offset + memsz] = b"\x00" * (memsz - filesz)
            return u32(elf.header["e_entry"])

    def read_u8(self, addr: int) -> int:
        buf, off = self._resolve(addr, 1)
        return buf[off]

    def read_u16(self, addr: int) -> int:
        buf, off = self._resolve(addr, 2)
        return struct.unpack_from("<H", buf, off)[0]

    def read_u32(self, addr: int) -> int:
        buf, off = self._resolve(addr, 4)
        return struct.unpack_from("<I", buf, off)[0]

    def write_u8(self, addr: int, val: int) -> None:
        buf, off = self._resolve(addr, 1)
        buf[off] = val & 0xFF

    def write_u16(self, addr: int, val: int) -> None:
        buf, off = self._resolve(addr, 2)
        struct.pack_into("<H", buf, off, val & 0xFFFF)

    def write_u32(self, addr: int, val: int) -> None:
        buf, off = self._resolve(addr, 4)
        struct.pack_into("<I", buf, off, val & 0xFFFFFFFF)


def run_c1(elf_path: Path, log_path: Path, dump_path: Path | None, max_cycles: int) -> None:
    mem = MemorySpace()
    pc = mem.load_elf(elf_path)
    regs = [0] * 32

    log_lines: list[str] = []
    halted = False

    for _ in range(max_cycles):
        inst = mem.read_u32(pc)
        opcode = inst & 0x7F
        rd = (inst >> 7) & 0x1F
        funct3 = (inst >> 12) & 0x7
        rs1 = (inst >> 15) & 0x1F
        rs2 = (inst >> 20) & 0x1F
        funct7 = (inst >> 25) & 0x7F

        imm_i = sext(inst >> 20, 12)
        imm_s = sext(((inst >> 25) << 5) | ((inst >> 7) & 0x1F), 12)
        imm_b = sext(
            ((inst >> 31) << 12)
            | (((inst >> 7) & 0x1) << 11)
            | (((inst >> 25) & 0x3F) << 5)
            | (((inst >> 8) & 0xF) << 1),
            13,
        )
        imm_u = u32(inst & 0xFFFFF000)
        imm_j = sext(
            ((inst >> 31) << 20)
            | (((inst >> 12) & 0xFF) << 12)
            | (((inst >> 20) & 0x1) << 11)
            | (((inst >> 21) & 0x3FF) << 1),
            21,
        )

        next_pc = u32(pc + 4)
        rd_write = False
        wdata = 0
        mem_wstrb = 0
        mem_addr = 0
        mem_wdata = 0

        v1 = regs[rs1]
        v2 = regs[rs2]

        if opcode == 0x37:  # LUI
            rd_write = True
            wdata = imm_u
        elif opcode == 0x17:  # AUIPC
            rd_write = True
            wdata = u32(pc + imm_u)
        elif opcode == 0x6F:  # JAL
            rd_write = True
            wdata = u32(pc + 4)
            next_pc = u32(pc + imm_j)
        elif opcode == 0x67:  # JALR
            rd_write = True
            wdata = u32(pc + 4)
            next_pc = u32((v1 + imm_i) & ~1)
        elif opcode == 0x63:  # BRANCH
            taken = False
            if funct3 == 0x0:
                taken = v1 == v2
            elif funct3 == 0x1:
                taken = v1 != v2
            elif funct3 == 0x4:
                taken = s32(v1) < s32(v2)
            elif funct3 == 0x5:
                taken = s32(v1) >= s32(v2)
            elif funct3 == 0x6:
                taken = v1 < v2
            elif funct3 == 0x7:
                taken = v1 >= v2
            else:
                raise ValueError(f"Unknown branch funct3={funct3} at pc=0x{pc:08x}")
            if taken:
                next_pc = u32(pc + imm_b)
        elif opcode == 0x03:  # LOAD
            addr = u32(v1 + imm_i)
            rd_write = True
            if funct3 == 0x0:  # LB
                wdata = u32(sext(mem.read_u8(addr), 8))
            elif funct3 == 0x1:  # LH
                wdata = u32(sext(mem.read_u16(addr), 16))
            elif funct3 == 0x2:  # LW
                wdata = mem.read_u32(addr)
            elif funct3 == 0x4:  # LBU
                wdata = mem.read_u8(addr)
            elif funct3 == 0x5:  # LHU
                wdata = mem.read_u16(addr)
            else:
                raise ValueError(f"Unknown load funct3={funct3} at pc=0x{pc:08x}")
        elif opcode == 0x23:  # STORE
            addr = u32(v1 + imm_s)
            byte_off = addr & 0x3
            mem_addr = addr & ~0x3
            if funct3 == 0x0:  # SB
                mem.write_u8(addr, v2)
                mem_wstrb = 0x1 << byte_off
                mem_wdata = u32((v2 & 0xFF) << (8 * byte_off))
            elif funct3 == 0x1:  # SH
                mem.write_u16(addr, v2)
                mem_wstrb = 0x3 << byte_off
                mem_wdata = u32((v2 & 0xFFFF) << (8 * byte_off))
            elif funct3 == 0x2:  # SW
                mem.write_u32(addr, v2)
                mem_wstrb = 0xF
                mem_wdata = u32(v2)
            else:
                raise ValueError(f"Unknown store funct3={funct3} at pc=0x{pc:08x}")
        elif opcode == 0x13:  # OP-IMM
            rd_write = True
            shamt = rs2
            if funct3 == 0x0:  # ADDI
                wdata = u32(v1 + imm_i)
            elif funct3 == 0x2:  # SLTI
                wdata = 1 if s32(v1) < imm_i else 0
            elif funct3 == 0x3:  # SLTIU
                wdata = 1 if v1 < u32(imm_i) else 0
            elif funct3 == 0x4:  # XORI
                wdata = u32(v1 ^ u32(imm_i))
            elif funct3 == 0x6:  # ORI
                wdata = u32(v1 | u32(imm_i))
            elif funct3 == 0x7:  # ANDI
                wdata = u32(v1 & u32(imm_i))
            elif funct3 == 0x1:  # SLLI
                wdata = u32(v1 << shamt)
            elif funct3 == 0x5:
                if (funct7 & 0x20) != 0:  # SRAI
                    wdata = u32(s32(v1) >> shamt)
                else:  # SRLI
                    wdata = u32(v1 >> shamt)
            else:
                raise ValueError(f"Unknown op-imm funct3={funct3} at pc=0x{pc:08x}")
        elif opcode == 0x33:  # OP
            rd_write = True
            shamt = v2 & 0x1F
            if funct3 == 0x0:
                wdata = u32(v1 - v2) if (funct7 & 0x20) else u32(v1 + v2)
            elif funct3 == 0x1:  # SLL
                wdata = u32(v1 << shamt)
            elif funct3 == 0x2:  # SLT
                wdata = 1 if s32(v1) < s32(v2) else 0
            elif funct3 == 0x3:  # SLTU
                wdata = 1 if v1 < v2 else 0
            elif funct3 == 0x4:  # XOR
                wdata = u32(v1 ^ v2)
            elif funct3 == 0x5:
                wdata = u32(s32(v1) >> shamt) if (funct7 & 0x20) else u32(v1 >> shamt)
            elif funct3 == 0x6:  # OR
                wdata = u32(v1 | v2)
            elif funct3 == 0x7:  # AND
                wdata = u32(v1 & v2)
            else:
                raise ValueError(f"Unknown op funct3={funct3} at pc=0x{pc:08x}")
        elif opcode == 0x0B:  # custom-0: GPU_EXIT (funct3=0)
            if funct3 == 0x0:
                halted = True
            else:
                raise ValueError(f"Unknown custom-0 funct3={funct3} at pc=0x{pc:08x}")
        else:
            raise ValueError(f"Unsupported opcode=0x{opcode:02x} inst=0x{inst:08x} at pc=0x{pc:08x}")

        norm_rd = rd if (rd_write and rd != 0) else 0
        norm_wdata = u32(wdata) if norm_rd != 0 else 0
        if norm_rd != 0:
            regs[norm_rd] = norm_wdata

        log_lines.append(
            f"0,0,0x{pc:08x},0x{inst:08x},{norm_rd},0x{norm_wdata:08x},"
            f"0x{mem_wstrb:01x},0x{mem_addr:08x},0x{mem_wdata:08x}"
        )

        if halted:
            break
        pc = next_pc
    else:
        raise RuntimeError(f"Simulation exceeded max_cycles={max_cycles}")

    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_path.write_text("\n".join(log_lines) + "\n", encoding="utf-8")

    if dump_path is not None:
        dump_path.parent.mkdir(parents=True, exist_ok=True)
        dump_path.write_bytes(mem.dmem)


def main() -> int:
    parser = argparse.ArgumentParser(description="rv-simt Python Golden Model")
    parser.add_argument("elf", type=Path, help="Path to kernel ELF")
    parser.add_argument("--mode", default="c1", choices=["c1"], help="Execution mode")
    parser.add_argument("--log", type=Path, required=True, help="Output commit log path")
    parser.add_argument("--dump", type=Path, default=None, help="Output DMEM binary dump path")
    parser.add_argument("--max-cycles", type=int, default=100000, help="Max instructions")
    args = parser.parse_args()

    run_c1(args.elf, args.log, args.dump, args.max_cycles)
    return 0


if __name__ == "__main__":
    sys.exit(main())
