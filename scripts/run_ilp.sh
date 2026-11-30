#!/usr/bin/env bash
# Run ILP solvers on every .3pm benchmark, or on one specified instance.
# Usage:
#   bash scripts/run_ilp.sh [path_to_3pm_file_under_benchmarks/1993|all] [gurobi|cplex|both]

set -u

PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600
MEMORY_LIMIT_KB=$((12 * 1024 * 1024))
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks/1993"
SOLVER_DIR="$ROOT_DIR/solvers/ILP"
SOLVER="${2:-both}"

if [ "$#" -gt 2 ]; then
    echo "Usage: bash scripts/run_ilp.sh [path_to_3pm_file_under_benchmarks/1993|all] [gurobi|cplex|both]" >&2
    exit 1
fi

if [ ! -d "$BENCHMARK_DIR" ]; then
    echo "Error: Benchmark directory '$BENCHMARK_DIR' not found." >&2
    exit 1
fi
BENCHMARK_DIR="$(cd "$BENCHMARK_DIR" && pwd -P)"

if [ "$#" -eq 0 ] || [ "${1:-}" = "all" ]; then
    mapfile -d '' INSTANCES < <(
        find "$BENCHMARK_DIR" -type f -name '*.3pm' -print0 | sort -zV
    )
else
    if [ ! -f "$1" ]; then
        echo "Error: Instance file '$1' not found." >&2
        exit 1
    fi
    if ! INSTANCE_PATH="$(realpath -e -- "$1")"; then
        echo "Error: Could not resolve instance file '$1'." >&2
        exit 1
    fi
    case "$INSTANCE_PATH" in
        "$BENCHMARK_DIR"/*) INSTANCES=("$INSTANCE_PATH") ;;
        *)
            echo "Error: Instance file must be inside '$BENCHMARK_DIR'." >&2
            exit 1
            ;;
    esac
fi

if [ "${#INSTANCES[@]}" -eq 0 ]; then
    echo "Error: No .3pm benchmark files found." >&2
    exit 1
fi

if ! command -v timeout >/dev/null 2>&1; then
    echo "Error: the 'timeout' command is required." >&2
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

record_incomplete_result() {
    local instance="$1"
    local solver_name="$2"
    local status="$3"
    local elapsed="$4"

    "$PYTHON" "$SCRIPT_DIR/record_incomplete_result.py" \
        ilp "$instance" "$RESULT_CSV" "$status" "$elapsed" --solver "$solver_name"
}

run_solver() {
    local instance="$1"
    local solver_script="$2"
    local solver_name="$3"
    local limit="$4"
    local run_start
    local elapsed
    local status

    echo "Running $solver_name on $(basename "$instance") (limit ${limit}s)"
    run_start=$SECONDS
    if (
        ulimit -v "$MEMORY_LIMIT_KB" || exit
        set -o pipefail
        SOLVER_TIME_LIMIT="$limit" PYTHONUNBUFFERED=1 \
            timeout --signal=KILL "${limit}s" "$PYTHON" \
            "$SOLVER_DIR/$solver_script" "$instance" 2>&1 | tee "$RUN_LOG"
    ); then
        return 0
    else
        status=$?
    fi

    elapsed=$((SECONDS - run_start))
    if [ "$status" -eq 124 ] || {
        [ "$status" -eq 137 ] && [ "$elapsed" -ge "$((limit - 1))" ]
    }; then
        echo "TIMEOUT: $solver_name on $(basename "$instance")" >&2
        if ! record_incomplete_result "$instance" "$solver_name" "TIMEOUT" "$elapsed"; then
            echo "Error: Could not record timeout for $(basename "$instance")." >&2
            return 1
        fi
    elif [ "$status" -eq 137 ] || grep -Eiq \
        "MemoryError|out[ -]?of[ -]?memory|memory (limit|exhausted)|cannot allocate memory|failed to allocate|insufficient memory" \
        "$RUN_LOG"; then
        echo "MEMORY LIMIT: $solver_name on $(basename "$instance")" >&2
        if ! record_incomplete_result "$instance" "$solver_name" "MEMORY_LIMIT" "$elapsed"; then
            echo "Error: Could not record memory failure for $(basename "$instance")." >&2
        fi
        return 1
    else
        echo "Error (exit code $status): $solver_name on $(basename "$instance")" >&2
        return "$status"
    fi
}

FAILURES=0
echo "Found ${#INSTANCES[@]} benchmark(s) to run; maximum time is ${TIME_LIMIT}s and memory limit is 4 GiB per solver and file."

if ! RUN_LOG="$(mktemp)"; then
    echo "Error: Could not create a temporary solver log." >&2
    exit 1
fi
trap 'rm -f -- "$RUN_LOG"' EXIT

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
