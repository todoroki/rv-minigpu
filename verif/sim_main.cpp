#include <elf.h>
#include <verilated.h>
#include "Vtop.h"

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

namespace {

constexpr uint32_t kImemBase = 0x00000000u;
constexpr uint32_t kImemSize = 64u * 1024u;
constexpr uint32_t kDmemBase = 0x80000000u;
constexpr uint32_t kDmemSize = 64u * 1024u;

uint32_t read_u32_le(const std::vector<uint8_t>& mem, uint32_t off) {
    return static_cast<uint32_t>(mem[off]) |
           (static_cast<uint32_t>(mem[off + 1]) << 8) |
           (static_cast<uint32_t>(mem[off + 2]) << 16) |
           (static_cast<uint32_t>(mem[off + 3]) << 24);
}

bool load_elf(const std::string& path,
              std::vector<uint8_t>& imem,
              std::vector<uint8_t>& dmem) {
    std::ifstream ifs(path, std::ios::binary | std::ios::ate);
    if (!ifs) {
        std::cerr << "Failed to open ELF: " << path << "\n";
        return false;
    }
    std::streamsize size = ifs.tellg();
    ifs.seekg(0, std::ios::beg);
    std::vector<uint8_t> buf(static_cast<size_t>(size));
    if (!ifs.read(reinterpret_cast<char*>(buf.data()), size)) {
        std::cerr << "Failed to read ELF: " << path << "\n";
        return false;
    }

    if (buf.size() < sizeof(Elf32_Ehdr)) {
        std::cerr << "ELF too small\n";
        return false;
    }
    const auto* ehdr = reinterpret_cast<const Elf32_Ehdr*>(buf.data());
    if (std::memcmp(ehdr->e_ident, ELFMAG, SELFMAG) != 0 ||
        ehdr->e_ident[EI_CLASS] != ELFCLASS32) {
        std::cerr << "Not a valid ELF32 file\n";
        return false;
    }

    for (uint16_t i = 0; i < ehdr->e_phnum; ++i) {
        const size_t off = ehdr->e_phoff + static_cast<size_t>(i) * ehdr->e_phentsize;
        const auto* ph = reinterpret_cast<const Elf32_Phdr*>(buf.data() + off);
        if (ph->p_type != PT_LOAD || ph->p_memsz == 0) {
            continue;
        }

        uint8_t* dst = nullptr;
        uint32_t dst_off = 0;
        if (ph->p_vaddr >= kImemBase && ph->p_vaddr + ph->p_memsz <= kImemBase + kImemSize) {
            dst = imem.data();
            dst_off = ph->p_vaddr - kImemBase;
        } else if (ph->p_vaddr >= kDmemBase && ph->p_vaddr + ph->p_memsz <= kDmemBase + kDmemSize) {
            dst = dmem.data();
            dst_off = ph->p_vaddr - kDmemBase;
        } else {
            std::cerr << "PT_LOAD out of bounds: vaddr=0x" << std::hex << ph->p_vaddr << "\n";
            return false;
        }

        if (ph->p_filesz > 0) {
            std::memcpy(dst + dst_off, buf.data() + ph->p_offset, ph->p_filesz);
        }
        if (ph->p_memsz > ph->p_filesz) {
            std::memset(dst + dst_off + ph->p_filesz, 0, ph->p_memsz - ph->p_filesz);
        }
    }
    return true;
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    std::string elf_path;
    std::string log_path = "rtl.log";
    std::string dump_path;
    uint64_t max_cycles = 100000;

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--log" && i + 1 < argc) {
            log_path = argv[++i];
        } else if (arg == "--dump" && i + 1 < argc) {
            dump_path = argv[++i];
        } else if (arg == "--max-cycles" && i + 1 < argc) {
            max_cycles = std::stoull(argv[++i]);
        } else if (arg[0] != '-') {
            elf_path = arg;
        }
    }

    if (elf_path.empty()) {
        std::cerr << "Usage: sim_c1 <elf> [--log rtl.log] [--dump rtl_mem.bin]\n";
        return 1;
    }

    std::vector<uint8_t> imem(kImemSize, 0);
    std::vector<uint8_t> dmem(kDmemSize, 0);
    if (!load_elf(elf_path, imem, dmem)) {
        return 1;
    }

    FILE* log_fp = std::fopen(log_path.c_str(), "w");
    if (!log_fp) {
        std::cerr << "Failed to open log output: " << log_path << "\n";
        return 1;
    }

    auto* top = new Vtop;

    // Reset sequence
    top->clk = 0;
    top->rst_n = 0;
    top->imem_rdata = 0;
    top->dmem_rdata = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    top->clk = 0;
    top->rst_n = 1;

    bool finished = false;
    for (uint64_t cyc = 0; cyc < max_cycles; ++cyc) {
        top->clk = 0;
        top->eval();

        // Combinational IMEM read
        uint32_t iaddr = top->imem_addr;
        if (iaddr + 4 <= kImemSize) {
            top->imem_rdata = read_u32_le(imem, iaddr);
        } else {
            top->imem_rdata = 0;
        }
        top->eval();

        // Combinational DMEM read
        uint32_t daddr = top->dmem_addr;
        if (daddr >= kDmemBase && (daddr - kDmemBase) + 4 <= kDmemSize) {
            top->dmem_rdata = read_u32_le(dmem, daddr - kDmemBase);
        } else if (daddr + 4 <= kImemSize) {
            top->dmem_rdata = read_u32_le(imem, daddr);
        } else {
            top->dmem_rdata = 0;
        }
        top->eval();

        if (top->commit_valid) {
            uint32_t log_mem_addr = (top->dmem_wstrb != 0) ? top->dmem_addr : 0u;
            std::fprintf(log_fp,
                         "0,0,0x%08x,0x%08x,%u,0x%08x,0x%01x,0x%08x,0x%08x\n",
                         top->commit_pc,
                         top->commit_inst,
                         top->commit_rd,
                         top->commit_wdata,
                         top->dmem_wstrb,
                         log_mem_addr,
                         top->dmem_wdata);
        }

        if (top->halted) {
            finished = true;
            break;
        }

        // Synchronous DMEM write on posedge clk
        if (top->dmem_wstrb != 0) {
            if (daddr >= kDmemBase && (daddr - kDmemBase) + 4 <= kDmemSize) {
                uint32_t off = daddr - kDmemBase;
                uint32_t wdata = top->dmem_wdata;
                uint8_t wstrb = top->dmem_wstrb;
                for (int b = 0; b < 4; ++b) {
                    if (wstrb & (1 << b)) {
                        dmem[off + b] = static_cast<uint8_t>((wdata >> (8 * b)) & 0xFF);
                    }
                }
            }
        }

        top->clk = 1;
        top->eval();
    }

    std::fclose(log_fp);
    delete top;

    if (!finished) {
        std::cerr << "RTL simulation exceeded max_cycles=" << max_cycles << "\n";
        return 1;
    }

    if (!dump_path.empty()) {
        std::ofstream ofs(dump_path, std::ios::binary);
        ofs.write(reinterpret_cast<const char*>(dmem.data()), static_cast<std::streamsize>(dmem.size()));
    }

    return 0;
}
