#!/bin/bash
# Compile and simulate any phase using Icarus Verilog (iverilog + vvp)
# Usage: ./simulate.sh <path/to/tb.sv>  [extra .sv files...]
# Example: ./simulate.sh phase1_fundamentals/sram_sp/tb_sram_sp.sv

set -e

TB=$1
shift

if [ -z "$TB" ]; then
    echo "Usage: $0 <testbench.sv> [deps...]"
    exit 1
fi

# Collect all .sv files in the same directory as the testbench
DIR=$(dirname "$TB")
SRCS=$(find "$DIR" -name "*.sv" | tr '\n' ' ')

# Also include phase1 sram_sp since many modules depend on it
COMMON="phase1_fundamentals/sram_sp/sram_sp.sv"

OUT="sim_out/$(basename ${TB%.sv})"
mkdir -p sim_out

echo "Compiling: $TB"
iverilog -g2012 -o "$OUT" $SRCS $COMMON "$@" 2>&1 | head -40

echo "Running simulation..."
vvp "$OUT"
