#!/usr/bin/env bash
# Run MaxSAT formulations on every .3pm benchmark, or on one specified instance.
# Usage:
#   bash scripts/run_maxsat.sh [path_to_3pm_file|all] [enhanced|inaugural|both] [result_csv]

set -u

PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks"
SOLVER_DIR="$ROOT_DIR/solvers/MaxSAT_based"
FORMULATION="${2:-both}"
RESULT_NAME="${3:-}"

if [ "$#" -gt 3 ]; then
    echo "Usage: bash scripts/run_maxsat.sh [path_to_3pm_file|all] [enhanced|inaugural|both] [result_csv]" >&2
    exit 1
fi

if [ "$#" -eq 0 ] || [ "${1:-}" = "all" ]; then
    if [ ! -d "$BENCHMARK_DIR" ]; then
        echo "Error: Benchmark directory '$BENCHMARK_DIR' not found." >&2
        exit 1
    fi
    mapfile -d '' INSTANCES < <(
        find "$BENCHMARK_DIR" -type f -name '*.3pm' -print0 | sort -zV
    )
else
    if [ ! -f "$1" ]; then
        echo "Error: Instance file '$1' not found." >&2
        exit 1
    fi
    INSTANCES=("$1")
fi

if [ "${#INSTANCES[@]}" -eq 0 ]; then
    echo "Error: No .3pm benchmark files found." >&2
    exit 1
fi

case "$FORMULATION" in
    enhanced|e|inaugural|i|both) ;;
    *)
        echo "Unknown formulation: $FORMULATION" >&2
        echo "Available: enhanced, inaugural, both" >&2
        exit 1
        ;;
esac

if [ "$FORMULATION" = "both" ]; then
    FORMULATION_LIMIT=$((TIME_LIMIT / 2))
else
    FORMULATION_LIMIT=$TIME_LIMIT
fi

record_timeout() {
    local instance="$1"
    local result_name="$2"
    local limit="$3"

    "$PYTHON" - "$instance" "$result_name" "$limit" "$ROOT_DIR/result" <<'PY'
import csv
import os
import sys

input_path, result_name, elapsed, result_dir = sys.argv[1:]
os.makedirs(result_dir, exist_ok=True)
result_path = os.path.join(result_dir, os.path.basename(result_name))
row = {
    "input_file": os.path.basename(input_path),
    "wcnf_file": "",
    "status": "TIMEOUT",
    "cost": "",
    "model_size": 0,
    "encoding_time_seconds": "",
    "solve_time_seconds": elapsed,
    "encoder_output": "Timed out before the solver could write its result.",
}
fields = list(row)
exists = os.path.exists(result_path) and os.path.getsize(result_path) > 0
with open(result_path, "a", newline="", encoding="utf-8") as file:
    writer = csv.DictWriter(file, fieldnames=fields)
    if not exists:
        writer.writeheader()
    writer.writerow(row)
PY
}

run_solver() {
    local instance="$1"
    local solver_script="$2"
    local result_name="$3"
    local limit="$4"
    local solver_name
    solver_name="$(basename "$solver_script" .py)"

    echo "Running $solver_name on $(basename "$instance") (limit ${limit}s)"
    if [ -n "$RESULT_NAME" ]; then
        if timeout --signal=KILL "${limit}s" "$PYTHON" "$SOLVER_DIR/$solver_script" \
            "$instance" "$RESULT_NAME"; then
            return 0
        else
            local status=$?
        fi
    else
        if timeout --signal=KILL "${limit}s" "$PYTHON" "$SOLVER_DIR/$solver_script" "$instance"; then
            return 0
        else
            local status=$?
        fi
    fi

    if [ "$status" -eq 124 ] || [ "$status" -eq 137 ]; then
        echo "TIMEOUT: $solver_name on $(basename "$instance")" >&2
        record_timeout "$instance" "$result_name" "$limit"
    else
        echo "Error (exit code $status): $solver_name on $(basename "$instance")" >&2
        return "$status"
    fi
}

FAILURES=0
echo "Found ${#INSTANCES[@]} benchmark(s); maximum total solver time is ${TIME_LIMIT}s per file."

for INSTANCE in "${INSTANCES[@]}"; do
    echo ""
    echo "========================================"
    echo "Running MaxSAT on $(basename "$INSTANCE")"
    echo "========================================"

    case "$FORMULATION" in
        enhanced|e)
            result_name="${RESULT_NAME:-MSAT-E_rc2_results.csv}"
            run_solver "$INSTANCE" "run_E.py" "$result_name" "$FORMULATION_LIMIT" || FAILURES=$((FAILURES + 1))
            ;;
        inaugural|i)
            result_name="${RESULT_NAME:-MSAT-I_rc2_results.csv}"
            run_solver "$INSTANCE" "run_I.py" "$result_name" "$FORMULATION_LIMIT" || FAILURES=$((FAILURES + 1))
            ;;
        both)
            result_e="${RESULT_NAME:-MSAT-E_rc2_results.csv}"
            result_i="${RESULT_NAME:-MSAT-I_rc2_results.csv}"
            run_solver "$INSTANCE" "run_E.py" "$result_e" "$FORMULATION_LIMIT" || FAILURES=$((FAILURES + 1))
            run_solver "$INSTANCE" "run_I.py" "$result_i" "$FORMULATION_LIMIT" || FAILURES=$((FAILURES + 1))
            ;;
    esac
done

echo ""
echo "Finished ${#INSTANCES[@]} benchmark(s); failed runs: $FAILURES."
if [ "$FAILURES" -gt 0 ]; then
    exit 1
fi
