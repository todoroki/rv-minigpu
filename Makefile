DOCKER_IMAGE := rv-simt-env:latest
BUILD_DIR    := build

RISCV_PREFIX := riscv64-unknown-elf-
CC           := $(RISCV_PREFIX)gcc
OBJDUMP      := $(RISCV_PREFIX)objdump

COMMON_FLAGS     := -O2 -mno-save-restore -mno-relax -fno-builtin -ffreestanding -nostdlib
NO_REORDER_FLAGS ?= -fno-reorder-blocks -fno-thread-jumps
CFLAGS_C1        := -march=rv32i -mabi=ilp32 $(COMMON_FLAGS)
CFLAGS_G1        := -march=rv32i_zmmul_zicsr -mabi=ilp32 -DGPU_SIMT $(COMMON_FLAGS)
INCLUDES     := -Isw/common

C1_RTL       := stages/c1_single_cycle/rtl/fetch.sv \
                stages/c1_single_cycle/rtl/decode.sv \
                stages/c1_single_cycle/rtl/execute.sv \
                stages/c1_single_cycle/rtl/lsu.sv \
                stages/c1_single_cycle/rtl/writeback.sv \
                stages/c1_single_cycle/rtl/top.sv

G1_RTL       := stages/g1_single_warp/rtl/fetch.sv \
                stages/g1_single_warp/rtl/decode.sv \
                stages/g1_single_warp/rtl/execute.sv \
                stages/g1_single_warp/rtl/lsu.sv \
                stages/g1_single_warp/rtl/writeback.sv \
                stages/g1_single_warp/rtl/top.sv

G2_RTL       := stages/g2_divergence/rtl/reconverge.sv \
                stages/g2_divergence/rtl/fetch.sv \
                stages/g2_divergence/rtl/decode.sv \
                stages/g2_divergence/rtl/execute.sv \
                stages/g2_divergence/rtl/lsu.sv \
                stages/g2_divergence/rtl/writeback.sv \
                stages/g2_divergence/rtl/top.sv

G3_RTL       := stages/g3_warp_pipeline/rtl/reconverge.sv \
                stages/g3_warp_pipeline/rtl/scoreboard.sv \
                stages/g3_warp_pipeline/rtl/fetch.sv \
                stages/g3_warp_pipeline/rtl/decode.sv \
                stages/g3_warp_pipeline/rtl/execute.sv \
                stages/g3_warp_pipeline/rtl/lsu.sv \
                stages/g3_warp_pipeline/rtl/writeback.sv \
                stages/g3_warp_pipeline/rtl/top.sv

C1_KERNELS   := 00_add_scalar 00_rv32i_edge
G1_KERNELS   := 00_add_scalar 00_rv32i_edge 01_vecadd
G2_KERNELS   := 00_add_scalar 00_rv32i_edge 01_vecadd 02_relu_div
G3_KERNELS   := 00_add_scalar 00_rv32i_edge 01_vecadd 02_relu_div 03_mem_stream

.SECONDARY:
.PHONY: all docker-build c1 g1 g2 g3 clean

all: c1 g1 g2 g3

docker-build:
	docker build -t $(DOCKER_IMAGE) .

# --- C1: Single-Cycle RV32I ---
$(BUILD_DIR)/c1_%.elf: sw/common/link.ld sw/common/crt0.S sw/common/tiny_gpu.h sw/kernels/%/main.c
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS_C1) $(INCLUDES) -T sw/common/link.ld sw/common/crt0.S sw/kernels/$*/main.c -o $@
	$(OBJDUMP) -d $@ > $(BUILD_DIR)/c1_$*.dis

$(BUILD_DIR)/c1_%_golden.log $(BUILD_DIR)/c1_%_golden_mem.bin: $(BUILD_DIR)/c1_%.elf sim_py/golden_sim.py
	uv run python3 sim_py/golden_sim.py $< --mode=c1 --log=$(BUILD_DIR)/c1_$*_golden.log --dump=$(BUILD_DIR)/c1_$*_golden_mem.bin

$(BUILD_DIR)/Vtop_c1: $(C1_RTL) verif/sim_main.cpp verif/sim_common.hpp
	@mkdir -p $(BUILD_DIR)/obj_dir_c1
	verilator -Wall --cc --exe --build -j 0 \
		--Mdir $(BUILD_DIR)/obj_dir_c1 \
		--top-module top \
		-o $(abspath $(BUILD_DIR))/Vtop_c1 \
		$(C1_RTL) $(abspath verif/sim_main.cpp)

$(BUILD_DIR)/c1_%_rtl.log $(BUILD_DIR)/c1_%_rtl_mem.bin: $(BUILD_DIR)/Vtop_c1 $(BUILD_DIR)/c1_%.elf
	$(BUILD_DIR)/Vtop_c1 $(BUILD_DIR)/c1_$*.elf --log $(BUILD_DIR)/c1_$*_rtl.log --dump $(BUILD_DIR)/c1_$*_rtl_mem.bin

c1_test_%: $(BUILD_DIR)/c1_%_golden.log $(BUILD_DIR)/c1_%_rtl.log
	@echo "=== Verifying C1: $* ==="
	uv run python3 sim_py/diff_commits.py $(BUILD_DIR)/c1_$*_golden.log $(BUILD_DIR)/c1_$*_rtl.log \
		--dump-golden $(BUILD_DIR)/c1_$*_golden_mem.bin \
		--dump-rtl $(BUILD_DIR)/c1_$*_rtl_mem.bin

c1: $(addprefix c1_test_,$(C1_KERNELS))

# --- G1: Single-Warp 4-Lane SIMT ---
$(BUILD_DIR)/g1_%.elf: sw/common/link.ld sw/common/crt0.S sw/common/tiny_gpu.h sw/kernels/%/main.c
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS_G1) $(INCLUDES) -T sw/common/link.ld sw/common/crt0.S sw/kernels/$*/main.c -o $@
	$(OBJDUMP) -d $@ > $(BUILD_DIR)/g1_$*.dis

$(BUILD_DIR)/g1_%_golden.log $(BUILD_DIR)/g1_%_golden_mem.bin: $(BUILD_DIR)/g1_%.elf sim_py/golden_sim.py
	uv run python3 sim_py/golden_sim.py $< --mode=g1 --threads=4 --log=$(BUILD_DIR)/g1_$*_golden.log --dump=$(BUILD_DIR)/g1_$*_golden_mem.bin

$(BUILD_DIR)/Vtop_g1: $(G1_RTL) verif/sim_main_g1.cpp verif/sim_common.hpp
	@mkdir -p $(BUILD_DIR)/obj_dir_g1
	verilator -Wall --cc --exe --build -j 0 \
		--Mdir $(BUILD_DIR)/obj_dir_g1 \
		--top-module top \
		-o $(abspath $(BUILD_DIR))/Vtop_g1 \
		$(G1_RTL) $(abspath verif/sim_main_g1.cpp)

$(BUILD_DIR)/g1_%_rtl.log $(BUILD_DIR)/g1_%_rtl_mem.bin: $(BUILD_DIR)/Vtop_g1 $(BUILD_DIR)/g1_%.elf
	$(BUILD_DIR)/Vtop_g1 $(BUILD_DIR)/g1_$*.elf --log $(BUILD_DIR)/g1_$*_rtl.log --dump $(BUILD_DIR)/g1_$*_rtl_mem.bin

g1_test_%: $(BUILD_DIR)/g1_%_golden.log $(BUILD_DIR)/g1_%_rtl.log
	@echo "=== Verifying G1: $* ==="
	uv run python3 sim_py/diff_commits.py $(BUILD_DIR)/g1_$*_golden.log $(BUILD_DIR)/g1_$*_rtl.log \
		--dump-golden $(BUILD_DIR)/g1_$*_golden_mem.bin \
		--dump-rtl $(BUILD_DIR)/g1_$*_rtl_mem.bin

g1: $(addprefix g1_test_,$(G1_KERNELS))

# --- G2: Divergent SIMT (Hardware Reconvergence) ---
CFLAGS_G2    ?= $(CFLAGS_G1) $(NO_REORDER_FLAGS)

.PHONY: $(BUILD_DIR)/g2.flags.check
$(BUILD_DIR)/g2.flags: $(BUILD_DIR)/g2.flags.check
	@true
$(BUILD_DIR)/g2.flags.check:
	@mkdir -p $(BUILD_DIR)
	@echo "$(CFLAGS_G2)" | cmp -s - $(BUILD_DIR)/g2.flags || echo "$(CFLAGS_G2)" > $(BUILD_DIR)/g2.flags

$(BUILD_DIR)/g2_%.elf: sw/common/link.ld sw/common/crt0.S sw/common/tiny_gpu.h sw/kernels/%/main.c $(BUILD_DIR)/g2.flags
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS_G2) $(INCLUDES) -T sw/common/link.ld sw/common/crt0.S sw/kernels/$*/main.c -o $@
	$(OBJDUMP) -d $@ > $(BUILD_DIR)/g2_$*.dis

$(BUILD_DIR)/g2_%_golden.log $(BUILD_DIR)/g2_%_golden_mem.bin: $(BUILD_DIR)/g2_%.elf sim_py/golden_sim.py
	uv run python3 sim_py/golden_sim.py $< --mode=g2 --threads=4 --log=$(BUILD_DIR)/g2_$*_golden.log --dump=$(BUILD_DIR)/g2_$*_golden_mem.bin

$(BUILD_DIR)/Vtop_g2: $(G2_RTL) verif/sim_main_g2.cpp verif/sim_common.hpp
	@mkdir -p $(BUILD_DIR)/obj_dir_g2
	verilator -Wall --cc --exe --build -j 0 \
		--Mdir $(BUILD_DIR)/obj_dir_g2 \
		--top-module top \
		-o $(abspath $(BUILD_DIR))/Vtop_g2 \
		$(G2_RTL) $(abspath verif/sim_main_g2.cpp)

$(BUILD_DIR)/g2_%_rtl.log $(BUILD_DIR)/g2_%_rtl_mem.bin: $(BUILD_DIR)/Vtop_g2 $(BUILD_DIR)/g2_%.elf
	$(BUILD_DIR)/Vtop_g2 $(BUILD_DIR)/g2_$*.elf --log $(BUILD_DIR)/g2_$*_rtl.log --dump $(BUILD_DIR)/g2_$*_rtl_mem.bin

g2_test_%: $(BUILD_DIR)/g2_%_golden.log $(BUILD_DIR)/g2_%_rtl.log
	@echo "=== Verifying G2: $* ==="
	uv run python3 sim_py/diff_commits.py $(BUILD_DIR)/g2_$*_golden.log $(BUILD_DIR)/g2_$*_rtl.log \
		--dump-golden $(BUILD_DIR)/g2_$*_golden_mem.bin \
		--dump-rtl $(BUILD_DIR)/g2_$*_rtl_mem.bin

g2: $(addprefix g2_test_,$(G2_KERNELS))

# --- G3: 1-Warp Pipeline + Scoreboard + High-Latency DRAM ---
CFLAGS_G3    ?= $(CFLAGS_G1) $(NO_REORDER_FLAGS)
G3_LATENCIES ?= 1 30 100

.PHONY: $(BUILD_DIR)/g3.flags.check
$(BUILD_DIR)/g3.flags: $(BUILD_DIR)/g3.flags.check
	@true
$(BUILD_DIR)/g3.flags.check:
	@mkdir -p $(BUILD_DIR)
	@echo "$(CFLAGS_G3)" | cmp -s - $(BUILD_DIR)/g3.flags || echo "$(CFLAGS_G3)" > $(BUILD_DIR)/g3.flags

$(BUILD_DIR)/g3_%.elf: sw/common/link.ld sw/common/crt0.S sw/common/tiny_gpu.h sw/kernels/%/main.c $(BUILD_DIR)/g3.flags
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS_G3) $(INCLUDES) -T sw/common/link.ld sw/common/crt0.S sw/kernels/$*/main.c -o $@
	$(OBJDUMP) -d $@ > $(BUILD_DIR)/g3_$*.dis

$(BUILD_DIR)/g3_%_golden.log $(BUILD_DIR)/g3_%_golden_mem.bin: $(BUILD_DIR)/g3_%.elf sim_py/golden_sim.py
	uv run python3 sim_py/golden_sim.py $< --mode=g2 --threads=4 --log=$(BUILD_DIR)/g3_$*_golden.log --dump=$(BUILD_DIR)/g3_$*_golden_mem.bin

$(BUILD_DIR)/Vtop_g3: $(G3_RTL) verif/sim_main_g3.cpp verif/sim_common.hpp
	@mkdir -p $(BUILD_DIR)/obj_dir_g3
	verilator -Wall --cc --exe --build -j 0 \
		--Mdir $(BUILD_DIR)/obj_dir_g3 \
		--top-module top \
		-o $(abspath $(BUILD_DIR))/Vtop_g3 \
		$(G3_RTL) $(abspath verif/sim_main_g3.cpp)

g3_test_%: $(BUILD_DIR)/g3_%_golden.log $(BUILD_DIR)/Vtop_g3 $(BUILD_DIR)/g3_%.elf
	@for lat in $(G3_LATENCIES); do \
		echo "=== Verifying G3 (lat=$$lat): $* ==="; \
		$(BUILD_DIR)/Vtop_g3 $(BUILD_DIR)/g3_$*.elf --mem-latency $$lat --log $(BUILD_DIR)/g3_$*_lat$${lat}_rtl.log --dump $(BUILD_DIR)/g3_$*_lat$${lat}_rtl_mem.bin || exit 1; \
		uv run python3 sim_py/diff_commits.py $(BUILD_DIR)/g3_$*_golden.log $(BUILD_DIR)/g3_$*_lat$${lat}_rtl.log \
			--dump-golden $(BUILD_DIR)/g3_$*_golden_mem.bin \
			--dump-rtl $(BUILD_DIR)/g3_$*_lat$${lat}_rtl_mem.bin || exit 1; \
	done

g3: $(addprefix g3_test_,$(G3_KERNELS))

clean:
	rm -rf $(BUILD_DIR)
