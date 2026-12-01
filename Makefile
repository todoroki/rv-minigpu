DOCKER_IMAGE := rv-simt-env:latest
BUILD_DIR    := build

RISCV_PREFIX := riscv64-unknown-elf-
CC           := $(RISCV_PREFIX)gcc
OBJDUMP      := $(RISCV_PREFIX)objdump

CFLAGS_C1    := -march=rv32i -mabi=ilp32 -O2 -mno-save-restore -mno-relax -fno-builtin -ffreestanding -nostdlib
INCLUDES     := -Isw/common

C1_RTL       := stages/c1_single_cycle/rtl/fetch.sv \
                stages/c1_single_cycle/rtl/decode.sv \
                stages/c1_single_cycle/rtl/execute.sv \
                stages/c1_single_cycle/rtl/lsu.sv \
                stages/c1_single_cycle/rtl/writeback.sv \
                stages/c1_single_cycle/rtl/top.sv

.PHONY: all docker-build c1 clean

all: c1

docker-build:
	docker build -t $(DOCKER_IMAGE) .

$(BUILD_DIR)/00_add_scalar.elf: sw/common/link.ld sw/common/crt0.S sw/common/tiny_gpu.h sw/kernels/00_add_scalar/main.c
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS_C1) $(INCLUDES) -T sw/common/link.ld sw/common/crt0.S sw/kernels/00_add_scalar/main.c -o $@
	$(OBJDUMP) -d $@ > $(BUILD_DIR)/00_add_scalar.dis

$(BUILD_DIR)/golden.log $(BUILD_DIR)/golden_mem.bin: $(BUILD_DIR)/00_add_scalar.elf sim_py/golden_sim.py
	uv run python3 sim_py/golden_sim.py $< --mode=c1 --log=$(BUILD_DIR)/golden.log --dump=$(BUILD_DIR)/golden_mem.bin

$(BUILD_DIR)/Vtop: $(C1_RTL) verif/sim_main.cpp
	@mkdir -p $(BUILD_DIR)/obj_dir
	verilator -Wall --cc --exe --build -j 0 \
		--Mdir $(BUILD_DIR)/obj_dir \
		--top-module top \
		-o $(abspath $(BUILD_DIR))/Vtop \
		$(C1_RTL) $(abspath verif/sim_main.cpp)

$(BUILD_DIR)/rtl.log $(BUILD_DIR)/rtl_mem.bin: $(BUILD_DIR)/Vtop $(BUILD_DIR)/00_add_scalar.elf
	$(BUILD_DIR)/Vtop $(BUILD_DIR)/00_add_scalar.elf --log $(BUILD_DIR)/rtl.log --dump $(BUILD_DIR)/rtl_mem.bin

c1: $(BUILD_DIR)/golden.log $(BUILD_DIR)/rtl.log
	uv run python3 sim_py/diff_commits.py $(BUILD_DIR)/golden.log $(BUILD_DIR)/rtl.log \
		--dump-golden $(BUILD_DIR)/golden_mem.bin \
		--dump-rtl $(BUILD_DIR)/rtl_mem.bin

clean:
	rm -rf $(BUILD_DIR)
