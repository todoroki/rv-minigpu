DOCKER_IMAGE := rv-simt-env:latest
BUILD_DIR    := build

RISCV_PREFIX := riscv64-unknown-elf-
CC           := $(RISCV_PREFIX)gcc
OBJDUMP      := $(RISCV_PREFIX)objdump

COMMON_FLAGS := -O2 -mno-save-restore -mno-relax -fno-builtin -ffreestanding -nostdlib
CFLAGS_C1    := -march=rv32i -mabi=ilp32 $(COMMON_FLAGS)
CFLAGS_G1    := -march=rv32i_zmmul_zicsr -mabi=ilp32 -DGPU_SIMT $(COMMON_FLAGS)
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

C1_KERNELS   := 00_add_scalar 00_rv32i_edge
G1_KERNELS   := 01_vecadd

.SECONDARY:
.PHONY: all docker-build c1 g1 clean

all: c1 g1

docker-build:
	docker build -t $(DOCKER_IMAGE) .

# --- C1: Single-Cycle RV32I ---
$(BUILD_DIR)/c1_%.elf: sw/common/link.ld sw/common/crt0.S sw/common/tiny_gpu.h sw/kernels/%/main.c
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS_C1) $(INCLUDES) -T sw/common/link.ld sw/common/crt0.S sw/kernels/$*/main.c -o $@
	$(OBJDUMP) -d $@ > $(BUILD_DIR)/c1_$*.dis

$(BUILD_DIR)/c1_%_golden.log $(BUILD_DIR)/c1_%_golden_mem.bin: $(BUILD_DIR)/c1_%.elf sim_py/golden_sim.py
	uv run python3 sim_py/golden_sim.py $< --mode=c1 --log=$(BUILD_DIR)/c1_$*_golden.log --dump=$(BUILD_DIR)/c1_$*_golden_mem.bin

$(BUILD_DIR)/Vtop_c1: $(C1_RTL) verif/sim_main.cpp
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

clean:
	rm -rf $(BUILD_DIR)
