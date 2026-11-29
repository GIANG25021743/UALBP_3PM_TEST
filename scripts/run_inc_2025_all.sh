#!/usr/bin/env bash
# Run INC_2025 on every .3pm benchmark with a 3600-second limit per file.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks"
SOLVER="$ROOT_DIR/solvers/Proposed/INC_2025.py"
PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600

if [ ! -d "$BENCHMARK_DIR" ]; then
    echo "Error: Benchmark directory '$BENCHMARK_DIR' not found." >&2
    exit 1
fi

if [ ! -f "$SOLVER" ]; then
    echo "Error: Solver '$SOLVER' not found." >&2
    exit 1
fi

if ! command -v timeout >/dev/null 2>&1; then
    echo "Error: the 'timeout' command is required." >&2
    exit 1
fi

mapfile -d '' INSTANCES < <(
    find "$BENCHMARK_DIR" -type f -name '*.3pm' -print0 | sort -zV
)

if [ "${#INSTANCES[@]}" -eq 0 ]; then
    echo "Error: No .3pm files found under '$BENCHMARK_DIR'." >&2
    exit 1
fi

RESULT_CSV="$ROOT_DIR/result/2025_results.csv"
declare -A COMPLETED_INPUTS=()
if [ -f "$RESULT_CSV" ]; then
    if ! COMPLETED_FILES=$("$PYTHON" - "$RESULT_CSV" <<'PY'
import csv
import sys

with open(sys.argv[1], newline="", encoding="utf-8") as file:
    reader = csv.DictReader(file)
    if reader.fieldnames is None or "Inputfile" not in reader.fieldnames:
        raise SystemExit(f"Error: '{sys.argv[1]}' has no Inputfile column.")
    for row in reader:
        if row.get("Inputfile"):
            print(row["Inputfile"])
PY
    ); then
        echo "Error: Could not read results from '$RESULT_CSV'." >&2
        exit 1
    fi
    while IFS= read -r INPUTFILE; do
        [ -n "$INPUTFILE" ] && COMPLETED_INPUTS["$INPUTFILE"]=1
    done <<< "$COMPLETED_FILES"
fi

PENDING_INSTANCES=()
for INSTANCE in "${INSTANCES[@]}"; do
    INPUTFILE="$(basename "$INSTANCE")"
    if [ -n "${COMPLETED_INPUTS[$INPUTFILE]:-}" ]; then
        echo "Skipping $INPUTFILE: already present in $(basename "$RESULT_CSV")."
    else
        PENDING_INSTANCES+=("$INSTANCE")
    fi
done
INSTANCES=("${PENDING_INSTANCES[@]}")

if [ "${#INSTANCES[@]}" -eq 0 ]; then
    echo "All selected benchmarks already have results; nothing to run."
    exit 0
fi

FAILURES=0
echo "Found ${#INSTANCES[@]} benchmark(s) to run; time limit is ${TIME_LIMIT}s per file."

for INSTANCE in "${INSTANCES[@]}"; do
    echo ""
    echo "========================================"
    echo "Running INC_2025 on $(basename "$INSTANCE")"
    echo "========================================"

    if timeout --signal=KILL "${TIME_LIMIT}s" "$PYTHON" "$SOLVER" "$INSTANCE"; then
        echo "Completed: $(basename "$INSTANCE")"
    else
        STATUS=$?
        if [ "$STATUS" -eq 124 ] || [ "$STATUS" -eq 137 ]; then
            echo "TIMEOUT after ${TIME_LIMIT}s: $(basename "$INSTANCE")" >&2
        else
            echo "Error (exit code $STATUS): $(basename "$INSTANCE")" >&2
            FAILURES=$((FAILURES + 1))
        fi
    fi
done

echo ""
echo "Finished ${#INSTANCES[@]} benchmark(s); failed runs: $FAILURES."
if [ "$FAILURES" -gt 0 ]; then
    exit 1
fi
