#!/bin/bash

# Clean start
rm -f work-obj*.cf cpu_pipeline.ghw

python3 assembler.py || exit 1

# Analyze with Synopsys option (all files in src/)
ghdl -a -fsynopsys src/ALU.vhd
ghdl -a -fsynopsys src/Instruction_Memory_Unit.vhd
ghdl -a -fsynopsys src/Slow_Memory.vhd
ghdl -a -fsynopsys src/Direct_Cache.vhd
ghdl -a -fsynopsys src/TwoWay_Cache.vhd
ghdl -a -fsynopsys src/Error_Check.vhd
ghdl -a -fsynopsys src/Main_Memory.vhd
ghdl -a -fsynopsys src/Enhanced_Cache.vhd
ghdl -a -fsynopsys src/Register_Bank.vhd
ghdl -a -fsynopsys src/Control_Unit.vhd
ghdl -a -fsynopsys src/CPU_Pipeline.vhd
ghdl -a -fsynopsys src/TestBench/cpu_pipeline_TB.vhd

# Elaborate and simulate
ghdl -e -fsynopsys cpu_pipeline_tb
# 1000 cycles x 8 ns: one pass through instruction memory (256 instructions)
# plus time for cache misses and stores, which wait for the slow main memory
ghdl -r -fsynopsys cpu_pipeline_tb --wave=cpu_pipeline.ghw --stop-time=8000ns --ieee-asserts=disable-at-0

# View waveform (GHW format, unlike VCD, includes arrays such as the register file)
gtkwave cpu_pipeline.ghw

