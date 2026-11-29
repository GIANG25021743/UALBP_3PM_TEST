#!/usr/bin/env bash
# Run SAT solvers on every .3pm benchmark, or on one specified instance.
# When all solvers are selected, the 3600-second case budget is split equally.
# Usage:
#   bash scripts/run_sat.sh [path_to_3pm_file|all] [solver]

set -u

PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks"
SOLVER_DIR="$ROOT_DIR/solvers/SAT_based"
SOLVERS=(
    "cadical-str:Cadical-STR.py"
    "cadical-bs-e:Cadical-BS-E.py"
    "cadical-bs-i:Cadical-BS-I.py"
    "cadical-su-e:Cadical-SU-E.py"
    "cadical-su-i:Cadical-SU-I.py"
    "maplesat-str:Maplesat-STR.py"
    "maplesat-bs-e:Maplesat-BS-E.py"
    "maplesat-bs-i:Maplesat-BS-I.py"
    "maplesat-su-e:Maplesat-SU-E.py"
    "maplesat-su-i:Maplesat-SU-I.py"
)

if [ "$#" -gt 2 ]; then
    echo "Usage: bash scripts/run_sat.sh [path_to_3pm_file|all] [solver]" >&2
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

SELECTED_SOLVER="${2:-}"
if [ -n "$SELECTED_SOLVER" ]; then
    FOUND=0
    for entry in "${SOLVERS[@]}"; do
        if [ "${entry%%:*}" = "$SELECTED_SOLVER" ]; then
            SELECTED_SOLVERS=("$entry")
            FOUND=1
            break
        fi
    done
    if [ "$FOUND" -eq 0 ]; then
        echo "Unknown solver: $SELECTED_SOLVER" >&2
        echo "Available: ${SOLVERS[*]%%:*}" >&2
        exit 1
    fi
else
    SELECTED_SOLVERS=("${SOLVERS[@]}")
fi

if [ "${#SELECTED_SOLVERS[@]}" -eq 1 ]; then
    SOLVER_LIMIT=$TIME_LIMIT
else
    SOLVER_LIMIT=$((TIME_LIMIT / ${#SELECTED_SOLVERS[@]}))
fi

if ! command -v timeout >/dev/null 2>&1; then
    echo "Error: the 'timeout' command is required." >&2
    exit 1
fi

record_timeout() {
    local instance="$1"
    local solver_name="$2"
    local limit="$3"

    PYTHONPATH="$SOLVER_DIR" "$PYTHON" - "$instance" "$solver_name" "$limit" <<'PY'
import sys

from sat_csv import write_result

input_path, solver_name, elapsed = sys.argv[1:]
with open(input_path, "r", encoding="utf-8") as file:
    lines = [line.strip() for line in file if line.strip()]
header = next(line for line in lines if not line.startswith("c"))
n, m, c = map(int, header.split())
write_result(
    input_path, solver_name, n, m, c, "", "", "", elapsed, "TIMEOUT"
)
PY
}

FAILURES=0
echo "Found ${#INSTANCES[@]} benchmark(s); maximum total time is ${TIME_LIMIT}s per file."

for INSTANCE in "${INSTANCES[@]}"; do
    echo ""
    echo "========================================"
    echo "Running SAT solvers on $(basename "$INSTANCE")"
    echo "========================================"

    for entry in "${SELECTED_SOLVERS[@]}"; do
        solver_name="${entry%%:*}"
        solver_file="${entry#*:}"
        echo "Running $solver_name (limit ${SOLVER_LIMIT}s)"

        if timeout --signal=KILL "${SOLVER_LIMIT}s" \
            "$PYTHON" "$SOLVER_DIR/$solver_file" "$INSTANCE"; then
            continue
        else
            STATUS=$?
        fi

        if [ "$STATUS" -eq 124 ] || [ "$STATUS" -eq 137 ]; then
            echo "TIMEOUT: $solver_name on $(basename "$INSTANCE")" >&2
            record_timeout "$INSTANCE" "$solver_name" "$SOLVER_LIMIT"
        else
            echo "Error (exit code $STATUS): $solver_name on $(basename "$INSTANCE")" >&2
            FAILURES=$((FAILURES + 1))
        fi
    done
done

echo ""
echo "Finished ${#INSTANCES[@]} benchmark(s); failed runs: $FAILURES."
if [ "$FAILURES" -gt 0 ]; then
    exit 1
fi
