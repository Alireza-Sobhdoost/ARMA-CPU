#!/bin/bash
# Checks the pipelined CPU against the single-cycle CPU.
# Every tests/*.asm program (plus src/program.data) is run on both CPUs, and
# both must make the same register and memory writes in the same order.
# Without arguments it first runs the data cache unit test.
# A program with a line "; expect: hits=N misses=M" also checks the data
# cache counters of the pipeline at the end of the run.
# Everything runs twice, with main memory latency 10 and 3.
# Usage: tests/run_tests.sh [program.asm ...]

cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Analyze (VHDL-2008 is needed by the comparison testbench)
for f in ALU Instruction_Memory_Unit Memory_Unit PC_Unit Register_Bank Control_Unit \
         Slow_Memory Direct_Cache CPU CPU_Pipeline \
         TestBench/cpu_compare_TB TestBench/direct_cache_TB; do
    ghdl -a --std=08 -fsynopsys --workdir="$WORK" "src/$f.vhd" || exit 1
done

# Main memory latencies to test: some freeze bugs only show up with certain
# latencies (e.g. depending on the miss time modulo the 3 ADD-ST micro-ops)
LATENCIES="10 3"

# Runs the comparison in directory $1 (which holds the program.data to use)
# with main memory latency $2; more generics (expected cache counts) may follow
run_compare() {
    (dir=$1 lat=$2; shift 2
     cd "$dir" && ghdl --elab-run --std=08 -fsynopsys --workdir="$WORK" cpu_compare_tb \
        -gLatency="$lat" "$@" --ieee-asserts=disable-at-0 2>&1)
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
    # Data cache on its own: data and number of busy cycles for hits and misses
    for lat in $LATENCIES; do
        out=$(cd "$WORK" && ghdl --elab-run --std=08 -fsynopsys --workdir="$WORK" direct_cache_tb \
            -gLatency="$lat" --ieee-asserts=disable-at-0 2>&1)
        report "src/TestBench/direct_cache_TB.vhd  [latency $lat]" "$out" $?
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
    # A line "; expect: hits=N misses=M" asks to check the cache counters
    expect=()
    line=$(grep -o 'expect: hits=[0-9]* misses=[0-9]*' "$asm" | head -1)
    if [ -n "$line" ]; then
        hits=${line#*hits=}; hits=${hits%% *}
        misses=${line#*misses=}
        expect=(-gExpectHits="$hits" -gExpectMisses="$misses")
    fi
    for lat in $LATENCIES; do
        out=$(run_compare "$dir" "$lat" "${expect[@]}")
        report "$asm  [latency $lat]" "$out" $?
    done
done

# The program currently in src/program.data
if [ $# -eq 0 ]; then
    mkdir -p "$WORK/current" && cp src/program.data "$WORK/current/"
    for lat in $LATENCIES; do
        out=$(run_compare "$WORK/current" "$lat")
        report "src/program.data  [latency $lat]" "$out" $?
    done
fi

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
