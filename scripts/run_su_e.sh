#!/usr/bin/env bash
# Run Cadical-SU-E on every .3pm benchmark, or on one specified instance.
# Usage:
#   bash scripts/run_su_e.sh [path_to_3pm_file_under_benchmarks/1993|all]

set -u

PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600
MEMORY_LIMIT_KB=$((12 * 1024 * 1024))
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks/1993"
SOLVER_DIR="$ROOT_DIR/solvers/SAT_based"
SOLVER_NAME="Cadical-SU-E"
SOLVER_FILE="Cadical-SU-E.py"
RESULT_CSV="$ROOT_DIR/result/${SOLVER_NAME}_results.csv"

if [ "$#" -gt 1 ]; then
    echo "Usage: bash scripts/run_su_e.sh [path_to_3pm_file_under_benchmarks/1993|all]" >&2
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

SOLVER_LIMIT=$TIME_LIMIT

if ! command -v timeout >/dev/null 2>&1; then
    echo "Error: the 'timeout' command is required." >&2
    exit 1
fi

record_incomplete_result() {
    local instance="$1"
    local elapsed="$2"
    local status="$3"

    "$PYTHON" "$SCRIPT_DIR/record_incomplete_result.py" \
        sat "$instance" "$RESULT_CSV" "$status" "$elapsed"
}

FAILURES=0
echo "Found ${#INSTANCES[@]} benchmark(s); running $SOLVER_NAME with a ${TIME_LIMIT}s time limit and 4 GiB memory limit per file."

if ! RUN_LOG="$(mktemp)"; then
    echo "Error: Could not create a temporary solver log." >&2
    exit 1
fi
trap 'rm -f -- "$RUN_LOG"' EXIT

for INSTANCE in "${INSTANCES[@]}"; do
    echo ""
    echo "========================================"
    echo "Running $SOLVER_NAME on $(basename "$INSTANCE")"
    echo "========================================"

    echo "Running $SOLVER_NAME (limit ${SOLVER_LIMIT}s)"
    RUN_START=$SECONDS
    if (
        ulimit -v "$MEMORY_LIMIT_KB" || exit
        set -o pipefail
        PYTHONUNBUFFERED=1 timeout --signal=KILL "${SOLVER_LIMIT}s" \
            "$PYTHON" "$SOLVER_DIR/$SOLVER_FILE" "$INSTANCE" 2>&1 |
            tee "$RUN_LOG"
    ); then
        continue
    else
        STATUS=$?
    fi

    ELAPSED=$((SECONDS - RUN_START))
    if [ "$STATUS" -eq 124 ] || {
        [ "$STATUS" -eq 137 ] && [ "$ELAPSED" -ge "$((SOLVER_LIMIT - 1))" ]
    }; then
        echo "TIMEOUT: $SOLVER_NAME on $(basename "$INSTANCE")" >&2
        if ! record_incomplete_result "$INSTANCE" "$ELAPSED" "TIMEOUT"; then
            echo "Error: Could not record timeout for $(basename "$INSTANCE")." >&2
            FAILURES=$((FAILURES + 1))
        fi
    elif [ "$STATUS" -eq 137 ] || grep -Eiq \
        "MemoryError|out[ -]?of[ -]?memory|memory (limit|exhausted)|cannot allocate memory|failed to allocate|insufficient memory" \
        "$RUN_LOG"; then
        echo "MEMORY LIMIT: $SOLVER_NAME on $(basename "$INSTANCE")" >&2
        if ! record_incomplete_result "$INSTANCE" "$ELAPSED" "MEMORY_LIMIT"; then
            echo "Error: Could not record memory failure for $(basename "$INSTANCE")." >&2
        fi
        FAILURES=$((FAILURES + 1))
    else
        echo "Error (exit code $STATUS): $SOLVER_NAME on $(basename "$INSTANCE")" >&2
        FAILURES=$((FAILURES + 1))
    fi
done

echo ""
echo "Finished ${#INSTANCES[@]} benchmark(s); failed runs: $FAILURES."
if [ "$FAILURES" -gt 0 ]; then
    exit 1
fi
