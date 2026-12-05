#!/usr/bin/env python3
"""Python Golden Model for rv-simt (C1: RV32I, G1: Lockstep SIMT, G2: Divergent SIMT)."""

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


class MemoryOutOfBoundsError(RuntimeError):
    pass


class DivergenceError(RuntimeError):
    pass


class CallDepthError(RuntimeError):
    pass


class MemorySpace:
    def __init__(self) -> None:
        self.imem = bytearray(IMEM_SIZE)
        self.dmem = bytearray(DMEM_SIZE)

    def _resolve(
        self,
        addr: int,
        size: int,
        pc: int = 0,
        tid: int = 0,
        allow_imem: bool = True,
        allow_dmem: bool = True,
    ) -> tuple[bytearray, int]:
        addr = u32(addr)
        if allow_imem and IMEM_BASE <= addr and addr + size <= IMEM_BASE + IMEM_SIZE:
            return self.imem, addr - IMEM_BASE
        if allow_dmem and DMEM_BASE <= addr and addr + size <= DMEM_BASE + DMEM_SIZE:
            return self.dmem, addr - DMEM_BASE
        raise MemoryOutOfBoundsError(
            f"Memory access out of bounds or invalid region: addr=0x{addr:08x} size={size} "
            f"at pc=0x{pc:08x} tid={tid}"
        )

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

    def fetch_u32(self, addr: int) -> int:
        buf, off = self._resolve(addr, 4, pc=addr, tid=0, allow_imem=True, allow_dmem=False)
        return struct.unpack_from("<I", buf, off)[0]

    def read_u8(self, addr: int, pc: int = 0, tid: int = 0) -> int:
        buf, off = self._resolve(addr, 1, pc, tid)
        return buf[off]

    def read_u16(self, addr: int, pc: int = 0, tid: int = 0) -> int:
        buf, off = self._resolve(addr, 2, pc, tid)
        return struct.unpack_from("<H", buf, off)[0]

    def read_u32(self, addr: int, pc: int = 0, tid: int = 0) -> int:
        buf, off = self._resolve(addr, 4, pc, tid)
        return struct.unpack_from("<I", buf, off)[0]

    def write_u8(self, addr: int, val: int, pc: int = 0, tid: int = 0) -> None:
        buf, off = self._resolve(addr, 1, pc, tid, allow_imem=False, allow_dmem=True)
        buf[off] = val & 0xFF

    def write_u16(self, addr: int, val: int, pc: int = 0, tid: int = 0) -> None:
        buf, off = self._resolve(addr, 2, pc, tid, allow_imem=False, allow_dmem=True)
        struct.pack_into("<H", buf, off, val & 0xFFFF)

    def write_u32(self, addr: int, val: int, pc: int = 0, tid: int = 0) -> None:
        buf, off = self._resolve(addr, 4, pc, tid, allow_imem=False, allow_dmem=True)
        struct.pack_into("<I", buf, off, val & 0xFFFFFFFF)


def read_csr(csr_addr: int, tid: int, wid: int, num_threads: int, num_warps: int, pc: int) -> int:
    if csr_addr == 0xCC0:
        return tid
    if csr_addr == 0xCC1:
        return wid
    if csr_addr == 0xCC2:
        return num_threads
    if csr_addr == 0xCC3:
        return num_warps
    raise ValueError(f"Unsupported CSR addr=0x{csr_addr:03x} at pc=0x{pc:08x}")


def reconverge_select(
    pcs: list[int], call_depths: list[int], eligible: list[bool]
) -> tuple[bool, int, list[bool]]:
    eligible_indices = [t for t, ok in enumerate(eligible) if ok]
    if not eligible_indices:
        return False, 0, [False] * len(pcs)

    max_depth = max(call_depths[t] for t in eligible_indices)
    min_pc = min(pcs[t] for t in eligible_indices if call_depths[t] == max_depth)
    active_mask = [
        eligible[t] and (call_depths[t] == max_depth) and (pcs[t] == min_pc)
        for t in range(len(pcs))
    ]
    return True, min_pc, active_mask


def run_sim(
    elf_path: Path,
    log_path: Path,
    dump_path: Path | None,
    max_cycles: int,
    num_threads: int,
    mode: str,
) -> None:
    mem = MemorySpace()
    entry_pc = mem.load_elf(elf_path)
    regs = [[0] * 32 for _ in range(num_threads)]
    pcs = [entry_pc] * num_threads
    call_depths = [0] * num_threads
    exited = [False] * num_threads
    wid = 0
    num_warps = 1

    log_lines: list[str] = []
    total_warp_cycles = 0
    total_active_thread_insts = 0

    for _ in range(max_cycles):
        if mode == "g2":
            eligible = [not e for e in exited]
            any_eligible, pc, active_mask = reconverge_select(pcs, call_depths, eligible)
            if not any_eligible:
                break
        else:
            if all(exited):
                break
            pc = pcs[0]
            active_mask = [not e for e in exited]

        total_warp_cycles += 1
        total_active_thread_insts += sum(1 for a in active_mask if a)

        inst = mem.fetch_u32(pc)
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

        # Call/Return detection (track x1/ra only; -mno-relax expands `call` to auipc ra + jalr ra, off(ra))
        is_call = (opcode == 0x6F and rd == 1) or (opcode == 0x67 and rd == 1)
        is_ret = opcode == 0x67 and rd != 1 and rs1 == 1

        lane_next_pcs: list[int] = list(pcs)
        lane_branch_taken: list[bool] = []
        lane_jalr_targets: list[int] = []
        pending_stores: list[tuple[int, int, int, int]] = []  # (tid, addr, funct3, v2)

        for tid in range(num_threads):
            if not active_mask[tid]:
                continue

            next_pc = u32(pc + 4)
            rd_write = False
            wdata = 0
            mem_wstrb = 0
            mem_addr = 0
            mem_wdata = 0
            taken = False
            lane_exit = False

            v1 = regs[tid][rs1]
            v2 = regs[tid][rs2]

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
                lane_jalr_targets.append(next_pc)
            elif opcode == 0x63:  # BRANCH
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
                lane_branch_taken.append(taken)
            elif opcode == 0x03:  # LOAD
                addr = u32(v1 + imm_i)
                rd_write = True
                if funct3 == 0x0:  # LB
                    wdata = u32(sext(mem.read_u8(addr, pc, tid), 8))
                elif funct3 == 0x1:  # LH
                    wdata = u32(sext(mem.read_u16(addr, pc, tid), 16))
                elif funct3 == 0x2:  # LW
                    wdata = mem.read_u32(addr, pc, tid)
                elif funct3 == 0x4:  # LBU
                    wdata = mem.read_u8(addr, pc, tid)
                elif funct3 == 0x5:  # LHU
                    wdata = mem.read_u16(addr, pc, tid)
                else:
                    raise ValueError(f"Unknown load funct3={funct3} at pc=0x{pc:08x}")
            elif opcode == 0x23:  # STORE
                addr = u32(v1 + imm_s)
                byte_off = addr & 0x3
                mem_addr = addr & ~0x3
                if funct3 == 0x0:  # SB
                    mem_wstrb = 0x1 << byte_off
                    mem_wdata = u32((v2 & 0xFF) << (8 * byte_off))
                elif funct3 == 0x1:  # SH
                    mem_wstrb = 0x3 << byte_off
                    mem_wdata = u32((v2 & 0xFFFF) << (8 * byte_off))
                elif funct3 == 0x2:  # SW
                    mem_wstrb = 0xF
                    mem_wdata = u32(v2)
                else:
                    raise ValueError(f"Unknown store funct3={funct3} at pc=0x{pc:08x}")
                pending_stores.append((tid, addr, funct3, v2))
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
            elif opcode == 0x33:  # OP (+ Zmmul)
                rd_write = True
                if funct7 == 0x01:  # Zmmul
                    if funct3 == 0x0:  # MUL
                        wdata = u32(s32(v1) * s32(v2))
                    elif funct3 == 0x1:  # MULH
                        wdata = u32((s32(v1) * s32(v2)) >> 32)
                    elif funct3 == 0x2:  # MULHSU
                        wdata = u32((s32(v1) * u32(v2)) >> 32)
                    elif funct3 == 0x3:  # MULHU
                        wdata = u32((u32(v1) * u32(v2)) >> 32)
                    else:
                        raise ValueError(f"Unsupported MULDIV funct3={funct3} at pc=0x{pc:08x}")
                else:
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
            elif opcode == 0x73:  # SYSTEM (CSRRS read-only)
                if funct3 == 0x2:
                    csr_addr = (inst >> 20) & 0xFFF
                    rd_write = True
                    wdata = read_csr(csr_addr, tid, wid, num_threads, num_warps, pc)
                else:
                    raise ValueError(f"Unsupported SYSTEM funct3={funct3} at pc=0x{pc:08x}")
            elif opcode == 0x0B:  # custom-0: GPU_EXIT (funct3=0)
                if funct3 == 0x0:
                    lane_exit = True
                else:
                    raise ValueError(f"Unknown custom-0 funct3={funct3} at pc=0x{pc:08x}")
            else:
                raise ValueError(
                    f"Unsupported opcode=0x{opcode:02x} inst=0x{inst:08x} at pc=0x{pc:08x}"
                )

            norm_rd = rd if (rd_write and rd != 0) else 0
            norm_wdata = u32(wdata) if norm_rd != 0 else 0
            if norm_rd != 0:
                regs[tid][norm_rd] = norm_wdata

            log_lines.append(
                f"{wid},{tid},0x{pc:08x},0x{inst:08x},{norm_rd},0x{norm_wdata:08x},"
                f"0x{mem_wstrb:01x},0x{mem_addr:08x},0x{mem_wdata:08x}"
            )

            if lane_exit:
                exited[tid] = True
            else:
                lane_next_pcs[tid] = next_pc
                if mode == "g2":
                    if is_call:
                        if call_depths[tid] == 0xFF:
                            raise CallDepthError(f"call_depth overflow at pc=0x{pc:08x} tid={tid}")
                        call_depths[tid] += 1
                    elif is_ret:
                        if call_depths[tid] == 0:
                            raise CallDepthError(f"call_depth underflow at pc=0x{pc:08x} tid={tid}")
                        call_depths[tid] -= 1

        # Divergence checks for G1 lockstep mode only
        if mode == "g1":
            if opcode == 0x63 and len(set(lane_branch_taken)) > 1:
                raise DivergenceError(
                    f"Branch divergence detected at pc=0x{pc:08x}: taken={lane_branch_taken}"
                )
            if opcode == 0x67 and len(set(lane_jalr_targets)) > 1:
                raise DivergenceError(
                    f"JALR target divergence detected at pc=0x{pc:08x}: "
                    f"targets={[hex(p) for p in lane_jalr_targets]}"
                )

        # Commit stores in ascending tid order (last-writer-wins)
        for tid, addr, f3, v2 in pending_stores:
            if f3 == 0x0:
                mem.write_u8(addr, v2, pc, tid)
            elif f3 == 0x1:
                mem.write_u16(addr, v2, pc, tid)
            elif f3 == 0x2:
                mem.write_u32(addr, v2, pc, tid)

        pcs = lane_next_pcs
    else:
        raise RuntimeError(f"Simulation exceeded max_cycles={max_cycles}")

    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_path.write_text("\n".join(log_lines) + "\n", encoding="utf-8")

    if dump_path is not None:
        dump_path.parent.mkdir(parents=True, exist_ok=True)
        dump_path.write_bytes(mem.dmem)

    if mode == "g2" and total_warp_cycles > 0:
        util = (total_active_thread_insts / (total_warp_cycles * num_threads)) * 100.0
        print(
            f"[Golden G2 Metrics] Total Warp Cycles: {total_warp_cycles}, "
            f"Total Active Thread Insts: {total_active_thread_insts}, "
            f"Average SIMD Utilization: {util:.2f}%"
        )


def main() -> int:
    parser = argparse.ArgumentParser(description="rv-simt Python Golden Model")
    parser.add_argument("elf", type=Path, help="Path to kernel ELF")
    parser.add_argument("--mode", default="c1", choices=["c1", "g1", "g2"], help="Execution mode")
    parser.add_argument("--threads", type=int, default=None, help="Number of threads per warp")
    parser.add_argument("--log", type=Path, required=True, help="Output commit log path")
    parser.add_argument("--dump", type=Path, default=None, help="Output DMEM binary dump path")
    parser.add_argument("--max-cycles", type=int, default=100000, help="Max instructions")
    args = parser.parse_args()

    num_threads = args.threads if args.threads is not None else (4 if args.mode in ("g1", "g2") else 1)
    run_sim(args.elf, args.log, args.dump, args.max_cycles, num_threads, args.mode)
    return 0


if __name__ == "__main__":
    sys.exit(main())
