#!/usr/bin/env bash
# Run CP-SAT on every .3pm benchmark, or on one specified instance.
# Usage:
#   bash scripts/run_cpsat.sh
#   bash scripts/run_cpsat.sh <path_to_3pm_file_under_benchmarks/1993>

set -u

PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600
MEMORY_LIMIT_KB=$((12 * 1024 * 1024))
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks/1993"
SOLVER="$ROOT_DIR/solvers/CPSAT/CPSAT.py"

if [ "$#" -gt 1 ]; then
    echo "Usage: bash scripts/run_cpsat.sh [path_to_3pm_file_under_benchmarks/1993]" >&2
    exit 1
fi

if [ ! -d "$BENCHMARK_DIR" ]; then
    echo "Error: Benchmark directory '$BENCHMARK_DIR' not found." >&2
    exit 1
fi
BENCHMARK_DIR="$(cd "$BENCHMARK_DIR" && pwd -P)"

if [ ! -f "$SOLVER" ]; then
    echo "Error: Solver '$SOLVER' not found." >&2
    exit 1
fi

if ! command -v timeout >/dev/null 2>&1; then
    echo "Error: the 'timeout' command is required." >&2
    exit 1
fi

if [ "$#" -eq 1 ]; then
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
else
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

record_incomplete_result() {
    local instance="$1"
    local status="$2"
    local elapsed="$3"

    "$PYTHON" "$SCRIPT_DIR/record_incomplete_result.py" \
        cpsat "$instance" "$RESULT_CSV" "$status" "$elapsed"
}

echo "Found ${#INSTANCES[@]} benchmark(s) to run; CP-SAT limit is ${TIME_LIMIT}s with a 4 GiB memory limit per solve."
FAILURES=0

if ! RUN_LOG="$(mktemp)"; then
    echo "Error: Could not create a temporary solver log." >&2
    exit 1
fi
trap 'rm -f -- "$RUN_LOG"' EXIT

for INSTANCE in "${INSTANCES[@]}"; do
    echo ""
    echo "========================================"
    echo "Running CP-SAT on $(basename "$INSTANCE")"
    echo "========================================"

    RUN_START=$SECONDS
    if (
        ulimit -v "$MEMORY_LIMIT_KB" || exit
        set -o pipefail
        PYTHONUNBUFFERED=1 timeout --signal=KILL "${TIME_LIMIT}s" \
            "$PYTHON" "$SOLVER" "$INSTANCE" 2>&1 | tee "$RUN_LOG"
    ); then
        echo "Completed: $(basename "$INSTANCE")"
    else
        STATUS=$?
        ELAPSED=$((SECONDS - RUN_START))
        if [ "$STATUS" -eq 124 ] || {
            [ "$STATUS" -eq 137 ] && [ "$ELAPSED" -ge "$((TIME_LIMIT - 1))" ]
        }; then
            echo "TIMEOUT: $(basename "$INSTANCE")" >&2
            if ! record_incomplete_result "$INSTANCE" "TIMEOUT" "$ELAPSED"; then
                echo "Error: Could not record timeout for $(basename "$INSTANCE")." >&2
                FAILURES=$((FAILURES + 1))
            fi
        elif [ "$STATUS" -eq 137 ] || grep -Eiq \
            "MemoryError|out[ -]?of[ -]?memory|memory (limit|exhausted)|cannot allocate memory|failed to allocate|insufficient memory" \
            "$RUN_LOG"; then
            echo "MEMORY LIMIT: $(basename "$INSTANCE")" >&2
            if ! record_incomplete_result "$INSTANCE" "MEMORY_LIMIT" "$ELAPSED"; then
                echo "Error: Could not record memory failure for $(basename "$INSTANCE")." >&2
            fi
            FAILURES=$((FAILURES + 1))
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
