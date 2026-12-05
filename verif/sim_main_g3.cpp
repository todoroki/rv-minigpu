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
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace {

constexpr int kNumThreads = 4;

struct MemTxn {
    uint64_t ready_cycle;
    uint8_t  tag;
    bool     we;
    uint8_t  mask;
    uint32_t addr[kNumThreads];
    uint32_t wdata[kNumThreads];
    uint8_t  wstrb[kNumThreads];
    uint32_t rdata[kNumThreads];
    bool     applied;
};

int popcount4(uint32_t v) {
    int c = 0;
    for (int i = 0; i < kNumThreads; ++i) {
        if ((v >> i) & 1u) ++c;
    }
    return c;
}

std::string format_commit_line(int wid, int tid, uint32_t pc, uint32_t inst,
                               uint32_t rd, uint32_t wdata,
                               uint32_t wstrb, uint32_t mem_addr, uint32_t mem_wdata) {
    char buf[160];
    std::snprintf(buf, sizeof(buf),
                  "%d,%d,0x%08x,0x%08x,%u,0x%08x,0x%01x,0x%08x,0x%08x",
                  wid, tid, pc, inst, rd, wdata, wstrb, mem_addr, mem_wdata);
    return std::string(buf);
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    std::string elf_path;
    std::string log_path = "rtl.log";
    std::string dump_path;
    uint64_t max_cycles = 500000;
    uint64_t mem_latency = 30;

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--log" && i + 1 < argc) {
            log_path = argv[++i];
        } else if (arg == "--dump" && i + 1 < argc) {
            dump_path = argv[++i];
        } else if (arg == "--max-cycles" && i + 1 < argc) {
            max_cycles = std::stoull(argv[++i]);
        } else if (arg == "--mem-latency" && i + 1 < argc) {
            mem_latency = std::stoull(argv[++i]);
            if (mem_latency < 1) mem_latency = 1;
        } else if (arg[0] != '-') {
            elf_path = arg;
        }
    }

    if (elf_path.empty()) {
        std::cerr << "Usage: Vtop_g3 <elf> [--log rtl.log] [--dump rtl_mem.bin] [--mem-latency N]\n";
        return 1;
    }

    std::vector<uint8_t> imem(sim_common::kImemSize, 0);
    std::vector<uint8_t> dmem(sim_common::kDmemSize, 0);
    if (!sim_common::load_elf32(elf_path, imem, dmem)) {
        return 1;
    }

    auto* top = new Vtop;

    // Reset sequence
    top->clk = 0;
    top->rst_n = 0;
    top->imem_rdata = 0;
    top->mem_req_ready = 1;
    top->mem_resp_valid = 0;
    top->mem_resp_tag = 0;
    for (int t = 0; t < kNumThreads; ++t) {
        top->mem_resp_rdata[t] = 0;
    }
    top->eval();
    top->clk = 1;
    top->eval();
    top->clk = 0;
    top->rst_n = 1;

    std::deque<MemTxn> mem_queue;
    std::map<uint32_t, std::vector<std::string>> commit_buf;

    bool finished = false;
    uint64_t total_cycles = 0;
    uint64_t issued_warp_insts = 0;
    uint64_t total_active_thread_insts = 0;
    uint64_t state_cnt[6] = {0, 0, 0, 0, 0, 0};

    for (uint64_t cyc = 0; cyc < max_cycles; ++cyc) {
        // 1. Drive clocked DRAM response if top of queue has reached ready_cycle
        if (!mem_queue.empty() && mem_queue.front().ready_cycle <= cyc) {
            MemTxn& txn = mem_queue.front();
            if (!txn.applied) {
                if (txn.we) {
                    // Apply stores in ascending tid order (last-writer-wins)
                    for (int t = 0; t < kNumThreads; ++t) {
                        if ((txn.mask >> t) & 1u) {
                            sim_common::write_word_strb_checked(
                                txn.addr[t], txn.wstrb[t], txn.wdata[t], dmem);
                        }
                    }
                } else {
                    for (int t = 0; t < kNumThreads; ++t) {
                        if ((txn.mask >> t) & 1u) {
                            uint32_t rval = 0;
                            sim_common::read_word_checked(txn.addr[t], imem, dmem, rval);
                            txn.rdata[t] = rval;
                        } else {
                            txn.rdata[t] = 0;
                        }
                    }
                }
                txn.applied = true;
            }
            top->mem_resp_valid = 1;
            top->mem_resp_tag = txn.tag;
            for (int t = 0; t < kNumThreads; ++t) {
                top->mem_resp_rdata[t] = txn.rdata[t];
            }
        } else {
            top->mem_resp_valid = 0;
            top->mem_resp_tag = 0;
            for (int t = 0; t < kNumThreads; ++t) {
                top->mem_resp_rdata[t] = 0;
            }
        }

        top->mem_req_ready = 1;
        top->clk = 0;
        top->eval();

        if (top->warp_done) {
            finished = true;
            break;
        }

        // 2. Combinational IMEM read
        uint32_t iaddr = top->imem_addr;
        if (iaddr + 4 > sim_common::kImemSize) {
            std::cerr << "[ERROR] IMEM out-of-bounds fetch: addr=0x"
                      << std::hex << iaddr << std::dec << " cycle=" << cyc << "\n";
            delete top;
            return 1;
        }
        top->imem_rdata = sim_common::read_u32_le(imem, iaddr);
        top->eval();

        if (top->depth_error) {
            std::cerr << "[ERROR] call_depth overflow/underflow at cycle=" << cyc << "\n";
            delete top;
            return 1;
        }

        // 3. Record exclusive warp state & issued metrics
        ++total_cycles;
        uint32_t st = top->warp_state;
        assert(st < 6);
        ++state_cnt[st];
        if (st == 0) {
            ++issued_warp_insts;
            total_active_thread_insts += static_cast<uint64_t>(popcount4(top->issued_mask));
        }

        // 4. Capture EX and LSU commits keyed by issue_seq
        if (top->ex_commit_valid != 0) {
            auto& vec = commit_buf[top->ex_commit_seq];
            for (int t = 0; t < kNumThreads; ++t) {
                if (((top->ex_commit_valid >> t) & 1u) == 0) continue;
                vec.push_back(format_commit_line(
                    0, t, top->ex_commit_pc, top->ex_commit_inst,
                    top->ex_commit_rd[t], top->ex_commit_wdata[t],
                    0, 0, 0));
            }
        }
        if (top->lsu_commit_valid != 0) {
            auto& vec = commit_buf[top->lsu_commit_seq];
            for (int t = 0; t < kNumThreads; ++t) {
                if (((top->lsu_commit_valid >> t) & 1u) == 0) continue;
                uint32_t wstrb = top->lsu_commit_wstrb[t];
                uint32_t maddr = (wstrb != 0) ? top->lsu_commit_addr[t] : 0u;
                uint32_t mwdata = (wstrb != 0) ? top->lsu_commit_wdata_mem[t] : 0u;
                vec.push_back(format_commit_line(
                    0, t, top->lsu_commit_pc, top->lsu_commit_inst,
                    top->lsu_commit_rd[t], top->lsu_commit_wdata[t],
                    wstrb, maddr, mwdata));
            }
        }

        // 5. Handle DRAM handshakes at posedge clk
        if (top->mem_req_valid && top->mem_req_ready) {
            MemTxn txn{};
            txn.ready_cycle = cyc + mem_latency;
            txn.tag = top->mem_req_tag;
            txn.we = (top->mem_req_we != 0);
            txn.mask = top->mem_req_mask;
            txn.applied = false;
            for (int t = 0; t < kNumThreads; ++t) {
                txn.addr[t] = top->mem_req_addr[t];
                txn.wdata[t] = top->mem_req_wdata[t];
                txn.wstrb[t] = top->mem_req_wstrb[t];
                if ((txn.mask >> t) & 1u) {
                    if (txn.we) {
                        if (txn.addr[t] < sim_common::kDmemBase ||
                            (txn.addr[t] - sim_common::kDmemBase) + 4 > sim_common::kDmemSize) {
                            std::cerr << "[ERROR] DMEM out-of-bounds write: addr=0x"
                                      << std::hex << txn.addr[t] << std::dec
                                      << " tid=" << t << " cycle=" << cyc << "\n";
                            delete top;
                            return 1;
                        }
                    } else {
                        uint32_t dummy = 0;
                        if (!sim_common::read_word_checked(txn.addr[t], imem, dmem, dummy)) {
                            std::cerr << "[ERROR] DMEM out-of-bounds read: addr=0x"
                                      << std::hex << txn.addr[t] << std::dec
                                      << " tid=" << t << " cycle=" << cyc << "\n";
                            delete top;
                            return 1;
                        }
                    }
                }
            }
            mem_queue.push_back(txn);
        }

        if (top->mem_resp_valid && top->mem_resp_ready) {
            mem_queue.pop_front();
        }

        top->clk = 1;
        top->eval();
    }

    delete top;

    if (!finished) {
        std::cerr << "RTL simulation exceeded max_cycles=" << max_cycles << "\n";
        return 1;
    }

    // Verify exclusive state sum == total_cycles and ISSUED == committed warp instructions
    uint64_t state_sum = 0;
    for (int i = 0; i < 6; ++i) state_sum += state_cnt[i];
    assert(state_sum == total_cycles);
    assert(state_cnt[0] == commit_buf.size());

    // Emit commit log sorted by issue_seq (and tid within each seq)
    FILE* log_fp = std::fopen(log_path.c_str(), "w");
    if (!log_fp) {
        std::cerr << "Failed to open log output: " << log_path << "\n";
        return 1;
    }
    for (const auto& kv : commit_buf) {
        for (const auto& line : kv.second) {
            std::fprintf(log_fp, "%s\n", line.c_str());
        }
    }
    std::fclose(log_fp);

    if (!dump_path.empty()) {
        std::ofstream ofs(dump_path, std::ios::binary);
        ofs.write(reinterpret_cast<const char*>(dmem.data()), static_cast<std::streamsize>(dmem.size()));
    }

    double warp_ipc = (total_cycles > 0) ? (static_cast<double>(issued_warp_insts) / total_cycles) : 0.0;
    double simd_util = (issued_warp_insts > 0)
                           ? (static_cast<double>(total_active_thread_insts) /
                              (static_cast<double>(issued_warp_insts) * kNumThreads)) * 100.0
                           : 0.0;
    double eff_ipc = (total_cycles > 0) ? (static_cast<double>(total_active_thread_insts) / total_cycles) : 0.0;

    auto pct = [&](uint64_t cnt) -> double {
        return (total_cycles > 0) ? (static_cast<double>(cnt) / total_cycles) * 100.0 : 0.0;
    };

    std::cout << "[RTL G3 Metrics (mem_latency=" << mem_latency << ")] "
              << "Total Cycles: " << total_cycles
              << ", Issued Warp Insts: " << issued_warp_insts
              << ", Warp IPC: " << std::fixed << std::setprecision(3) << warp_ipc
              << ", Avg SIMD Util: " << std::setprecision(2) << simd_util << "%"
              << ", Effective Thread IPC: " << std::setprecision(3) << eff_ipc << "\n";
    std::cout << "  State Breakdown: "
              << "ISSUED=" << state_cnt[0] << " (" << std::setprecision(1) << pct(state_cnt[0]) << "%), "
              << "STALL_CTRL=" << state_cnt[1] << " (" << pct(state_cnt[1]) << "%), "
              << "STALL_RAW_MEM=" << state_cnt[2] << " (" << pct(state_cnt[2]) << "%), "
              << "STALL_RAW_ALU=" << state_cnt[3] << " (" << pct(state_cnt[3]) << "%), "
              << "STALL_WAW=" << state_cnt[4] << " (" << pct(state_cnt[4]) << "%), "
              << "STALL_LSU=" << state_cnt[5] << " (" << pct(state_cnt[5]) << "%)\n";

    return 0;
}
