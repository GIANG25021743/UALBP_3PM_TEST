#!/usr/bin/env bash
# Run ILP solvers on every .3pm benchmark, or on one specified instance.
# Usage:
#   bash scripts/run_ilp.sh [path_to_3pm_file|all] [gurobi|cplex|both]

set -u

PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks"
SOLVER_DIR="$ROOT_DIR/solvers/ILP"
SOLVER="${2:-both}"

if [ "$#" -gt 2 ]; then
    echo "Usage: bash scripts/run_ilp.sh [path_to_3pm_file|all] [gurobi|cplex|both]" >&2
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

RESULT_CSV="$ROOT_DIR/result/ilp_results.csv"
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

case "$SOLVER" in
    gurobi|g|cplex|c|both) ;;
    *)
        echo "Unknown solver: $SOLVER" >&2
        echo "Available: gurobi, cplex, both" >&2
        exit 1
        ;;
esac

SOLVER_LIMIT=$TIME_LIMIT

record_timeout() {
    local instance="$1"
    local solver_name="$2"
    local limit="$3"

    "$PYTHON" - "$instance" "$solver_name" "$limit" "$ROOT_DIR/result" <<'PY'
import csv
import os
import sys

input_path, solver, elapsed, result_dir = sys.argv[1:]
with open(input_path, "r", encoding="utf-8") as file:
    lines = [line.strip() for line in file if line.strip()]
header = next(line for line in lines if not line.startswith("c"))
n, m, c = map(int, header.split())

os.makedirs(result_dir, exist_ok=True)
result_path = os.path.join(result_dir, "ilp_results.csv")
row = {
    "Inputfile": os.path.basename(input_path),
    "solver": solver,
    "n": n,
    "m": m,
    "c": c,
    "variables": "",
    "constraints": "",
    "bestvalue": "",
    "time": elapsed,
    "status": "TIME_LIMIT",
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
    local solver_name="$3"
    local limit="$4"

    echo "Running $solver_name on $(basename "$instance") (limit ${limit}s)"
    if SOLVER_TIME_LIMIT="$limit" timeout --signal=KILL "${limit}s" \
        "$PYTHON" "$SOLVER_DIR/$solver_script" "$instance"; then
        return 0
    else
        local status=$?
        if [ "$status" -eq 124 ] || [ "$status" -eq 137 ]; then
            echo "TIMEOUT: $solver_name on $(basename "$instance")" >&2
            record_timeout "$instance" "$solver_name" "$limit"
        else
            echo "Error (exit code $status): $solver_name on $(basename "$instance")" >&2
            return "$status"
        fi
    fi
}

FAILURES=0
echo "Found ${#INSTANCES[@]} benchmark(s) to run; maximum time is ${TIME_LIMIT}s per solver and file."

for INSTANCE in "${INSTANCES[@]}"; do
    echo ""
    echo "========================================"
    echo "Running ILP on $(basename "$INSTANCE")"
    echo "========================================"
    case "$SOLVER" in
        gurobi|g)
            run_solver "$INSTANCE" "GUROBI-7200s.py" "GUROBI" "$SOLVER_LIMIT" || FAILURES=$((FAILURES + 1))
            ;;
        cplex|c)
            run_solver "$INSTANCE" "CPLEX-7200s.py" "CPLEX" "$SOLVER_LIMIT" || FAILURES=$((FAILURES + 1))
            ;;
        both)
            run_solver "$INSTANCE" "GUROBI-7200s.py" "GUROBI" "$SOLVER_LIMIT" || FAILURES=$((FAILURES + 1))
            run_solver "$INSTANCE" "CPLEX-7200s.py" "CPLEX" "$SOLVER_LIMIT" || FAILURES=$((FAILURES + 1))
            ;;
    esac
done

echo ""
echo "Finished ${#INSTANCES[@]} benchmark(s); failed runs: $FAILURES."
if [ "$FAILURES" -gt 0 ]; then
    exit 1
fi
