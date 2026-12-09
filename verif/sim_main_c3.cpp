#include <verilated.h>
#include "Vtop.h"
#include "sim_common.hpp"

#include <cassert>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <random>
#include <string>
#include <vector>

namespace {

struct DmemTxn {
    uint64_t ready_cycle;
    bool     we;
    uint32_t addr;
    uint32_t wdata;
    uint8_t  wstrb;
    uint32_t rdata;
    bool     applied;
};

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    std::string elf_path;
    std::string log_path = "rtl.log";
    std::string dump_path;
    uint64_t max_cycles = 500000;
    uint64_t dmem_latency = 1;
    bool     random_wait = false;
    uint32_t seed = 42;

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--log" && i + 1 < argc) {
            log_path = argv[++i];
        } else if (arg == "--dump" && i + 1 < argc) {
            dump_path = argv[++i];
        } else if (arg == "--max-cycles" && i + 1 < argc) {
            max_cycles = std::stoull(argv[++i]);
        } else if (arg == "--dmem-latency" && i + 1 < argc) {
            dmem_latency = std::stoull(argv[++i]);
            if (dmem_latency < 1) dmem_latency = 1;
        } else if (arg == "--random-wait") {
            random_wait = true;
        } else if (arg == "--seed" && i + 1 < argc) {
            seed = static_cast<uint32_t>(std::stoul(argv[++i]));
        } else if (arg[0] != '-') {
            elf_path = arg;
        }
    }

    if (elf_path.empty()) {
        std::cerr << "Usage: Vtop_c3 <elf> [--log rtl.log] [--dump rtl_mem.bin] "
                  << "[--dmem-latency N] [--random-wait --seed S]\n";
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
    std::mt19937 rng(seed);
    std::uniform_int_distribution<int> ready_dist(0, 1);
    std::uniform_int_distribution<uint64_t> lat_dist(1, 8);

    // Reset sequence
    top->clk = 0;
    top->rst_n = 0;
    top->imem_rdata = 0;
    top->dmem_req_ready = 1;
    top->dmem_resp_valid = 0;
    top->dmem_resp_rdata = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    top->clk = 0;
    top->rst_n = 1;

    std::deque<DmemTxn> dmem_q;

    // Protocol stability trackers
    bool     prev_dmem_stall = false;
    bool     prev_dmem_we    = false;
    uint32_t prev_dmem_addr  = 0;
    uint32_t prev_dmem_wdata = 0;
    uint8_t  prev_dmem_wstrb = 0;

    uint8_t next_dmem_ready = random_wait ? static_cast<uint8_t>(ready_dist(rng)) : 1;

    bool finished = false;
    uint64_t total_cycles = 0;
    uint64_t retired_insts = 0;
    // 0:RETIRED, 1:STALL_DMEM, 2:BUBBLE_LOAD_USE, 3:BUBBLE_FLUSH, 4:BUBBLE_INIT_DRAIN
    uint64_t state_cnt[5] = {0, 0, 0, 0, 0};

    for (uint64_t cyc = 0; cyc < max_cycles; ++cyc) {
        // 1. Drive clocked DMEM response & sequential req_ready
        top->dmem_req_ready = next_dmem_ready;

        if (!dmem_q.empty() && dmem_q.front().ready_cycle <= cyc) {
            DmemTxn& txn = dmem_q.front();
            if (!txn.applied) {
                if (txn.we) {
                    sim_common::write_word_strb_checked(txn.addr, txn.wstrb, txn.wdata, dmem);
                } else {
                    uint32_t rval = 0;
                    sim_common::read_word_checked(txn.addr, imem, dmem, rval);
                    txn.rdata = rval;
                }
                txn.applied = true;
            }
            top->dmem_resp_valid = 1;
            top->dmem_resp_rdata = txn.rdata;
        } else {
            top->dmem_resp_valid = 0;
            top->dmem_resp_rdata = 0;
        }

        top->clk = 0;
        top->eval();

        if (top->halted) {
            finished = true;
            break;
        }

        // 2. Combinational IMEM read (only check OOB when !exit_in_pipe)
        uint32_t iaddr = top->imem_addr;
        if (!top->exit_in_pipe) {
            if (iaddr + 4 > sim_common::kImemSize) {
                std::cerr << "[ERROR] IMEM out-of-bounds fetch: addr=0x"
                          << std::hex << iaddr << std::dec << " cycle=" << cyc << "\n";
                std::fclose(log_fp);
                delete top;
                return 1;
            }
            top->imem_rdata = sim_common::read_u32_le(imem, iaddr);
        } else {
            top->imem_rdata = 0;
        }
        top->eval();

        // 3. DMEM valid/ready stability protocol check
        if (prev_dmem_stall) {
            if (!top->dmem_req_valid ||
                (top->dmem_req_we != 0) != prev_dmem_we ||
                top->dmem_req_addr != prev_dmem_addr ||
                top->dmem_req_wdata != prev_dmem_wdata ||
                top->dmem_req_wstrb != prev_dmem_wstrb) {
                std::cerr << "[PROTOCOL ERROR] DMEM req changed while stalled at cycle=" << cyc << "\n";
                std::fclose(log_fp);
                delete top;
                return 1;
            }
        }

        prev_dmem_stall = (top->dmem_req_valid && !top->dmem_req_ready);
        prev_dmem_we    = (top->dmem_req_we != 0);
        prev_dmem_addr  = top->dmem_req_addr;
        prev_dmem_wdata = top->dmem_req_wdata;
        prev_dmem_wstrb = top->dmem_req_wstrb;

        // 4. Record exclusive pipeline state
        ++total_cycles;
        uint32_t st = top->pipe_state;
        assert(st < 5);
        ++state_cnt[st];

        // 5. Unified WB commit log
        if (top->commit_valid) {
            ++retired_insts;
            std::fprintf(log_fp,
                         "0,0,0x%08x,0x%08x,%u,0x%08x,0x%01x,0x%08x,0x%08x\n",
                         top->commit_pc,
                         top->commit_inst,
                         top->commit_rd,
                         top->commit_wdata,
                         top->commit_mem_wstrb,
                         top->commit_mem_addr,
                         top->commit_mem_wdata);
        }

        // 6. Accept DMEM request & pop response at posedge clk
        if (top->dmem_req_valid && top->dmem_req_ready) {
            DmemTxn txn{};
            uint64_t lat = random_wait ? lat_dist(rng) : dmem_latency;
            txn.ready_cycle = cyc + lat;
            txn.we          = (top->dmem_req_we != 0);
            txn.addr        = top->dmem_req_addr;
            txn.wdata       = top->dmem_req_wdata;
            txn.wstrb       = top->dmem_req_wstrb;
            txn.rdata       = 0;
            txn.applied     = false;

            if (txn.we) {
                if (txn.addr < sim_common::kDmemBase ||
                    (txn.addr - sim_common::kDmemBase) + 4 > sim_common::kDmemSize) {
                    std::cerr << "[ERROR] DMEM out-of-bounds write: addr=0x"
                              << std::hex << txn.addr << std::dec << " cycle=" << cyc << "\n";
                    std::fclose(log_fp);
                    delete top;
                    return 1;
                }
            } else {
                uint32_t dummy = 0;
                if (!sim_common::read_word_checked(txn.addr, imem, dmem, dummy)) {
                    std::cerr << "[ERROR] DMEM out-of-bounds read: addr=0x"
                              << std::hex << txn.addr << std::dec << " cycle=" << cyc << "\n";
                    std::fclose(log_fp);
                    delete top;
                    return 1;
                }
            }
            dmem_q.push_back(txn);
        }
        if (top->dmem_resp_valid && top->dmem_resp_ready) {
            dmem_q.pop_front();
        }

        top->clk = 1;
        top->eval();

        if (random_wait) {
            next_dmem_ready = static_cast<uint8_t>(ready_dist(rng));
        }
    }

    std::fclose(log_fp);
    delete top;

    if (!finished) {
        std::cerr << "RTL simulation exceeded max_cycles=" << max_cycles << "\n";
        return 1;
    }

    uint64_t state_sum = 0;
    for (int i = 0; i < 5; ++i) state_sum += state_cnt[i];
    assert(state_sum == total_cycles);
    assert(state_cnt[0] == retired_insts);
    assert(retired_insts > 0);

    if (!dump_path.empty()) {
        std::ofstream ofs(dump_path, std::ios::binary);
        ofs.write(reinterpret_cast<const char*>(dmem.data()), static_cast<std::streamsize>(dmem.size()));
    }

    double cpi = static_cast<double>(total_cycles) / static_cast<double>(retired_insts);
    double ipc = static_cast<double>(retired_insts) / static_cast<double>(total_cycles);
    auto pct = [&](uint64_t cnt) -> double {
        return (static_cast<double>(cnt) / static_cast<double>(total_cycles)) * 100.0;
    };

    std::string mode_desc = random_wait
                                ? ("random-wait,seed=" + std::to_string(seed))
                                : ("dmem=" + std::to_string(dmem_latency));

    std::cout << "[RTL C3 Metrics (" << mode_desc << ")] "
              << "Total Cycles: " << total_cycles
              << ", Retired Insts: " << retired_insts
              << ", CPI: " << std::fixed << std::setprecision(3) << cpi
              << ", IPC: " << ipc << "\n";
    std::cout << "  Pipe Breakdown: "
              << "RETIRED=" << state_cnt[0] << " (" << std::setprecision(1) << pct(state_cnt[0]) << "%), "
              << "STALL_DMEM=" << state_cnt[1] << " (" << pct(state_cnt[1]) << "%), "
              << "BUBBLE_LOAD_USE=" << state_cnt[2] << " (" << pct(state_cnt[2]) << "%), "
              << "BUBBLE_FLUSH=" << state_cnt[3] << " (" << pct(state_cnt[3]) << "%), "
              << "BUBBLE_INIT_DRAIN=" << state_cnt[4] << " (" << pct(state_cnt[4]) << "%)\n";

    return 0;
}
