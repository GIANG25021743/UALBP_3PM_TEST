#!/usr/bin/env bash
# Run CP-SAT on every .3pm benchmark, or on one specified instance.
# Usage:
#   bash scripts/run_cpsat.sh
#   bash scripts/run_cpsat.sh <path_to_3pm_file>

set -u

PYTHON="${PYTHON:-python3}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks"
SOLVER="$ROOT_DIR/solvers/CPSAT/CPSAT.py"

if [ "$#" -gt 1 ]; then
    echo "Usage: bash scripts/run_cpsat.sh [path_to_3pm_file]" >&2
    exit 1
fi

if [ ! -f "$SOLVER" ]; then
    echo "Error: Solver '$SOLVER' not found." >&2
    exit 1
fi

if [ "$#" -eq 1 ]; then
    if [ ! -f "$1" ]; then
        echo "Error: Instance file '$1' not found." >&2
        exit 1
    fi
    INSTANCES=("$1")
else
    if [ ! -d "$BENCHMARK_DIR" ]; then
        echo "Error: Benchmark directory '$BENCHMARK_DIR' not found." >&2
        exit 1
    fi
    mapfile -d '' INSTANCES < <(
        find "$BENCHMARK_DIR" -type f -name '*.3pm' -print0 | sort -zV
    )
fi

if [ "${#INSTANCES[@]}" -eq 0 ]; then
    echo "Error: No .3pm benchmark files found." >&2
    exit 1
fi

RESULT_CSV="$ROOT_DIR/result/cpsat_results.csv"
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

echo "Found ${#INSTANCES[@]} benchmark(s) to run; CP-SAT limit is 3600 seconds per solve."
FAILURES=0

for INSTANCE in "${INSTANCES[@]}"; do
    echo ""
    echo "========================================"
    echo "Running CP-SAT on $(basename "$INSTANCE")"
    echo "========================================"

    if "$PYTHON" "$SOLVER" "$INSTANCE"; then
        echo "Completed: $(basename "$INSTANCE")"
    else
        STATUS=$?
        echo "Error (exit code $STATUS): $(basename "$INSTANCE")" >&2
        FAILURES=$((FAILURES + 1))
    fi
done

echo ""
echo "Finished ${#INSTANCES[@]} benchmark(s); failed runs: $FAILURES."

if [ "$FAILURES" -gt 0 ]; then
    exit 1
fi
