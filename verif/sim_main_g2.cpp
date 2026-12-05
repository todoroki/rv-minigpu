#include <verilated.h>
#include "Vtop.h"
#include "sim_common.hpp"

#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <string>
#include <vector>

namespace {
constexpr int kNumThreads = 4;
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
        std::cerr << "Usage: Vtop_g2 <elf> [--log rtl.log] [--dump rtl_mem.bin]\n";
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
    for (int t = 0; t < kNumThreads; ++t) {
        top->dmem_rdata[t] = 0;
    }
    top->eval();
    top->clk = 1;
    top->eval();
    top->clk = 0;
    top->rst_n = 1;

    bool finished = false;
    uint64_t total_warp_cycles = 0;
    uint64_t total_active_thread_insts = 0;

    for (uint64_t cyc = 0; cyc < max_cycles; ++cyc) {
        top->clk = 0;
        top->eval();

        if (top->warp_done) {
            finished = true;
            break;
        }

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

        // Combinational DMEM read ONLY for active lanes with dmem_re[t] == 1
        for (int t = 0; t < kNumThreads; ++t) {
            bool lane_re = ((top->dmem_re >> t) & 1u) != 0;
            if (lane_re) {
                uint32_t daddr = top->dmem_addr[t];
                uint32_t rval = 0;
                if (!sim_common::read_word_checked(daddr, imem, dmem, rval)) {
                    std::cerr << "[ERROR] DMEM out-of-bounds read: addr=0x"
                              << std::hex << daddr << " pc=0x" << top->commit_pc
                              << std::dec << " tid=" << t << "\n";
                    std::fclose(log_fp);
                    delete top;
                    return 1;
                }
                top->dmem_rdata[t] = rval;
            } else {
                top->dmem_rdata[t] = 0;
            }
        }
        top->eval();

        if (top->depth_error) {
            std::cerr << "[ERROR] call_depth overflow/underflow at pc=0x"
                      << std::hex << top->commit_pc << " inst=0x" << top->commit_inst
                      << std::dec << "\n";
            std::fclose(log_fp);
            delete top;
            return 1;
        }

        if (top->commit_valid != 0) {
            ++total_warp_cycles;
            for (int t = 0; t < kNumThreads; ++t) {
                if (((top->commit_valid >> t) & 1u) == 0) {
                    continue;
                }
                ++total_active_thread_insts;
                uint32_t log_mem_addr = (top->dmem_wstrb[t] != 0) ? top->dmem_addr[t] : 0u;
                std::fprintf(log_fp,
                             "0,%d,0x%08x,0x%08x,%u,0x%08x,0x%01x,0x%08x,0x%08x\n",
                             t,
                             top->commit_pc,
                             top->commit_inst,
                             top->commit_rd[t],
                             top->commit_wdata[t],
                             top->dmem_wstrb[t],
                             log_mem_addr,
                             top->dmem_wdata[t]);
            }
        }

        // Synchronous DMEM write for active lanes (in ascending tid order)
        for (int t = 0; t < kNumThreads; ++t) {
            if (((top->commit_valid >> t) & 1u) != 0 && top->dmem_wstrb[t] != 0) {
                if (!sim_common::write_word_strb_checked(
                        top->dmem_addr[t], top->dmem_wstrb[t], top->dmem_wdata[t], dmem)) {
                    std::cerr << "[ERROR] DMEM out-of-bounds write: addr=0x"
                              << std::hex << top->dmem_addr[t]
                              << " pc=0x" << top->commit_pc
                              << std::dec << " tid=" << t << "\n";
                    std::fclose(log_fp);
                    delete top;
                    return 1;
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

    if (total_warp_cycles > 0) {
        double util = (static_cast<double>(total_active_thread_insts) /
                       (static_cast<double>(total_warp_cycles) * kNumThreads)) *
                      100.0;
        std::cout << "[RTL G2 Metrics] Total Warp Cycles: " << total_warp_cycles
                  << ", Total Active Thread Insts: " << total_active_thread_insts
                  << ", Average SIMD Utilization: " << std::fixed << std::setprecision(2)
                  << util << "%\n";
    }

    return 0;
}
