#include <verilated.h>
#include "Vtop.h"
#include "sim_common.hpp"

#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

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
        std::cerr << "Usage: Vtop_c1 <elf> [--log rtl.log] [--dump rtl_mem.bin]\n";
        return 1;
    }

    std::vector<uint8_t> imem(sim_common::kImemSize, 0);
    std::vector<uint8_t> dmem(sim_common::kDmemSize, 0);
    if (!sim_common::load_elf32(elf_path, imem, dmem)) {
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

        // Combinational IMEM read with OOB check
        uint32_t iaddr = top->imem_addr;
        if (iaddr + 4 > sim_common::kImemSize) {
            std::cerr << "[ERROR] IMEM out-of-bounds fetch: addr=0x"
                      << std::hex << iaddr << std::dec << " cycle=" << cyc << "\n";
            std::fclose(log_fp);
            delete top;
            return 1;
        }
        top->imem_rdata = sim_common::read_u32_le(imem, iaddr);
        top->eval();

        uint32_t opcode = top->commit_inst & 0x7Fu;
        bool is_mem_inst = (opcode == 0x03u || opcode == 0x23u);

        // Combinational DMEM read with OOB check
        uint32_t daddr = top->dmem_addr;
        if (is_mem_inst) {
            uint32_t rval = 0;
            if (!sim_common::read_word_checked(daddr, imem, dmem, rval)) {
                std::cerr << "[ERROR] DMEM out-of-bounds access: addr=0x"
                          << std::hex << daddr << " pc=0x" << top->commit_pc
                          << std::dec << "\n";
                std::fclose(log_fp);
                delete top;
                return 1;
            }
            top->dmem_rdata = rval;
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

        // Synchronous DMEM write with OOB check
        if (top->dmem_wstrb != 0) {
            if (!sim_common::write_word_strb_checked(
                    top->dmem_addr, top->dmem_wstrb, top->dmem_wdata, dmem)) {
                std::cerr << "[ERROR] DMEM out-of-bounds write: addr=0x"
                          << std::hex << top->dmem_addr
                          << " pc=0x" << top->commit_pc << std::dec << "\n";
                std::fclose(log_fp);
                delete top;
                return 1;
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
