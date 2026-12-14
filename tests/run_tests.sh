#!/bin/bash
# Checks the pipelined CPU against the single-cycle CPU.
# Every tests/*.asm program (plus src/program.data) is run on both CPUs, and
# both must make the same register and memory writes in the same order.
# Without arguments it first runs the data cache unit tests.
# Every program runs with both data caches of the pipeline: direct-mapped and
# 2-way set-associative. A line "; expect: hits=N misses=M" checks the
# direct-mapped cache counters at the end of the run, a line
# "; expect-2way: hits=N misses=M" the 2-way cache counters.
# Everything runs with main memory latency 10 and 3.
# Usage: tests/run_tests.sh [program.asm ...]

cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Analyze (VHDL-2008 is needed by the comparison testbench)
for f in ALU Instruction_Memory_Unit Memory_Unit PC_Unit Register_Bank Control_Unit \
         Slow_Memory Direct_Cache TwoWay_Cache CPU CPU_Pipeline \
         TestBench/cpu_compare_TB TestBench/direct_cache_TB TestBench/twoway_cache_TB; do
    ghdl -a --std=08 -fsynopsys --workdir="$WORK" "src/$f.vhd" || exit 1
done

# Main memory latencies to test: some freeze bugs only show up with certain
# latencies (e.g. depending on the miss time modulo the 3 ADD-ST micro-ops)
LATENCIES="10 3"
# Data caches of the pipeline: 1 = direct-mapped, 2 = 2-way set-associative
WAYS="1 2"

# Runs the comparison in directory $1 (which holds the program.data to use)
# with main memory latency $2 and a cache of $3 ways; more generics (expected
# cache counts) may follow
run_compare() {
    (dir=$1 lat=$2 ways=$3; shift 3
     cd "$dir" && ghdl --elab-run --std=08 -fsynopsys --workdir="$WORK" cpu_compare_tb \
        -gLatency="$lat" -gWays="$ways" "$@" --ieee-asserts=disable-at-0 2>&1)
}

passed=0
failed=0
report() {   # name, output, exit code
    if [ "$3" -eq 0 ] && grep -q "PASS" <<< "$2"; then
        regs=$(grep -o 'Register writes compared: [0-9]*' <<< "$2" | grep -o '[0-9]*$')
        mems=$(grep -o 'Memory writes compared: [0-9]*' <<< "$2" | grep -o '[0-9]*$')
        cache=$(grep -o 'Cache: .*' <<< "$2" | sed 's/^Cache: //')
        echo "PASS  $1${regs:+    $regs register writes, $mems memory writes}${cache:+ | cache: $cache}"
        passed=$((passed + 1))
    else
        echo "FAIL  $1"
        grep -E "error|FAIL" <<< "$2" | sed 's/^.*(report error): /      /; s/^.*(assertion failure): /      /'
        failed=$((failed + 1))
    fi
}

programs=("$@")
if [ ${#programs[@]} -eq 0 ]; then
    programs=(tests/*.asm)
    # Data caches on their own: data and number of busy cycles for hits and misses
    for tb in direct_cache twoway_cache; do
        for lat in $LATENCIES; do
            out=$(cd "$WORK" && ghdl --elab-run --std=08 -fsynopsys --workdir="$WORK" ${tb}_tb \
                -gLatency="$lat" --ieee-asserts=disable-at-0 2>&1)
            report "src/TestBench/${tb}_TB.vhd  [latency $lat]" "$out" $?
        done
    done
fi

for asm in "${programs[@]}"; do
    dir="$WORK/$(basename "$asm" .asm)"
    mkdir -p "$dir"
    # Assemble (text after ';' is a comment)
    PYTHONDONTWRITEBYTECODE=1 python3 - "$asm" "$dir/program.data" <<'EOF' || { echo "FAIL  $asm (assembler error)"; failed=$((failed + 1)); continue; }
import sys
sys.path.insert(0, ".")
import assembler
lines = [l.split(";")[0].strip() for l in open(sys.argv[1])]
assembler.assemble([l for l in lines if l], sys.argv[2])
EOF
    for ways in $WAYS; do
        # "; expect: hits=N misses=M" (direct-mapped) or "; expect-2way: ..."
        # asks to check the cache counters
        if [ "$ways" = 1 ]; then key="expect"; name="direct"; else key="expect-2way"; name="2-way"; fi
        expect=()
        line=$(grep -o "; *$key: hits=[0-9]* misses=[0-9]*" "$asm" | head -1)
        if [ -n "$line" ]; then
            hits=${line#*hits=}; hits=${hits%% *}
            misses=${line#*misses=}
            expect=(-gExpectHits="$hits" -gExpectMisses="$misses")
        fi
        for lat in $LATENCIES; do
            out=$(run_compare "$dir" "$lat" "$ways" "${expect[@]}")
            report "$asm  [$name, latency $lat]" "$out" $?
        done
    done
done

# The program currently in src/program.data
if [ $# -eq 0 ]; then
    mkdir -p "$WORK/current" && cp src/program.data "$WORK/current/"
    for ways in $WAYS; do
        if [ "$ways" = 1 ]; then name="direct"; else name="2-way"; fi
        for lat in $LATENCIES; do
            out=$(run_compare "$WORK/current" "$lat" "$ways")
            report "src/program.data  [$name, latency $lat]" "$out" $?
        done
    done
fi

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
