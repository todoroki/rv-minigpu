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

struct ImemTxn {
    uint64_t ready_cycle;
    uint32_t addr;
    uint32_t rdata;
    bool     prepared;
};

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
    uint64_t imem_latency = 1;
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
        } else if (arg == "--imem-latency" && i + 1 < argc) {
            imem_latency = std::stoull(argv[++i]);
            if (imem_latency < 1) imem_latency = 1;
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
        std::cerr << "Usage: Vtop_c2 <elf> [--log rtl.log] [--dump rtl_mem.bin] "
                  << "[--imem-latency N] [--dmem-latency N] [--random-wait --seed S]\n";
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
    top->imem_req_ready = 1;
    top->imem_resp_valid = 0;
    top->imem_resp_rdata = 0;
    top->dmem_req_ready = 1;
    top->dmem_resp_valid = 0;
    top->dmem_resp_rdata = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    top->clk = 0;
    top->rst_n = 1;

    std::deque<ImemTxn> imem_q;
    std::deque<DmemTxn> dmem_q;

    // Protocol stability trackers
    bool     prev_imem_stall = false;
    uint32_t prev_imem_addr  = 0;

    bool     prev_dmem_stall = false;
    bool     prev_dmem_we    = false;
    uint32_t prev_dmem_addr  = 0;
    uint32_t prev_dmem_wdata = 0;
    uint8_t  prev_dmem_wstrb = 0;

    // Sequential req_ready values (never combinationally dependent on req_valid)
    uint8_t next_imem_ready = random_wait ? static_cast<uint8_t>(ready_dist(rng)) : 1;
    uint8_t next_dmem_ready = random_wait ? static_cast<uint8_t>(ready_dist(rng)) : 1;

    bool finished = false;
    uint64_t total_cycles = 0;
    uint64_t retired_insts = 0;
    uint64_t state_cnt[5] = {0, 0, 0, 0, 0}; // FETCH, DECODE, EXEC, MEM, WB

    for (uint64_t cyc = 0; cyc < max_cycles; ++cyc) {
        // 1. Drive clocked responses & sequential req_ready
        top->imem_req_ready = next_imem_ready;
        top->dmem_req_ready = next_dmem_ready;

        if (!imem_q.empty() && imem_q.front().ready_cycle <= cyc) {
            ImemTxn& txn = imem_q.front();
            if (!txn.prepared) {
                txn.rdata = sim_common::read_u32_le(imem, txn.addr);
                txn.prepared = true;
            }
            top->imem_resp_valid = 1;
            top->imem_resp_rdata = txn.rdata;
        } else {
            top->imem_resp_valid = 0;
            top->imem_resp_rdata = 0;
        }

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

        // 2. Protocol stability checks (valid && !ready must hold valid & payload next cycle)
        if (prev_imem_stall) {
            if (!top->imem_req_valid || top->imem_req_addr != prev_imem_addr) {
                std::cerr << "[PROTOCOL ERROR] IMEM req changed while stalled at cycle=" << cyc << "\n";
                std::fclose(log_fp);
                delete top;
                return 1;
            }
        }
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

        prev_imem_stall = (top->imem_req_valid && !top->imem_req_ready);
        prev_imem_addr  = top->imem_req_addr;

        prev_dmem_stall = (top->dmem_req_valid && !top->dmem_req_ready);
        prev_dmem_we    = (top->dmem_req_we != 0);
        prev_dmem_addr  = top->dmem_req_addr;
        prev_dmem_wdata = top->dmem_req_wdata;
        prev_dmem_wstrb = top->dmem_req_wstrb;

        // 3. Record FSM state cycles (excluding S_HALT)
        ++total_cycles;
        uint32_t st = top->fsm_state;
        assert(st < 5);
        ++state_cnt[st];

        // 4. Commit log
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

        // 5. Accept requests & pop responses at posedge clk
        if (top->imem_req_valid && top->imem_req_ready) {
            uint32_t iaddr = top->imem_req_addr;
            if (iaddr + 4 > sim_common::kImemSize) {
                std::cerr << "[ERROR] IMEM out-of-bounds fetch: addr=0x"
                          << std::hex << iaddr << std::dec << " cycle=" << cyc << "\n";
                std::fclose(log_fp);
                delete top;
                return 1;
            }
            uint64_t lat = random_wait ? lat_dist(rng) : imem_latency;
            imem_q.push_back(ImemTxn{cyc + lat, iaddr, 0, false});
        }
        if (top->imem_resp_valid && top->imem_resp_ready) {
            imem_q.pop_front();
        }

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

        // Update sequential req_ready for next cycle
        if (random_wait) {
            next_imem_ready = static_cast<uint8_t>(ready_dist(rng));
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
                                : ("imem=" + std::to_string(imem_latency) + ",dmem=" + std::to_string(dmem_latency));

    std::cout << "[RTL C2 Metrics (" << mode_desc << ")] "
              << "Total Cycles: " << total_cycles
              << ", Retired Insts: " << retired_insts
              << ", CPI: " << std::fixed << std::setprecision(3) << cpi
              << ", IPC: " << ipc << "\n";
    std::cout << "  FSM Breakdown: "
              << "FETCH=" << state_cnt[0] << " (" << std::setprecision(1) << pct(state_cnt[0]) << "%), "
              << "DECODE=" << state_cnt[1] << " (" << pct(state_cnt[1]) << "%), "
              << "EXEC=" << state_cnt[2] << " (" << pct(state_cnt[2]) << "%), "
              << "MEM=" << state_cnt[3] << " (" << pct(state_cnt[3]) << "%), "
              << "WB=" << state_cnt[4] << " (" << pct(state_cnt[4]) << "%)\n";

    return 0;
}
