#!/usr/bin/env bash
# Run MaxSAT formulations on every .3pm benchmark, or on one specified instance.
# Usage:
#   bash scripts/run_maxsat.sh [path_to_3pm_file_under_benchmarks/1993|all] [enhanced|inaugural|both] [result_csv]

set -u

PYTHON="${PYTHON:-python3}"
TIME_LIMIT=3600
MEMORY_LIMIT_KB=$((12 * 1024 * 1024))
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BENCHMARK_DIR="$ROOT_DIR/benchmarks/1993"
SOLVER_DIR="$ROOT_DIR/solvers/MaxSAT_based"
FORMULATION="${2:-both}"
RESULT_NAME="${3:-}"

if [ "$#" -gt 3 ]; then
    echo "Usage: bash scripts/run_maxsat.sh [path_to_3pm_file_under_benchmarks/1993|all] [enhanced|inaugural|both] [result_csv]" >&2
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

if ! command -v timeout >/dev/null 2>&1; then
    echo "Error: the 'timeout' command is required." >&2
    exit 1
fi

record_incomplete_result() {
    local instance="$1"
    local result_name="$2"
    local status="$3"
    local elapsed="$4"

    "$PYTHON" "$SCRIPT_DIR/record_incomplete_result.py" \
        maxsat "$instance" "$ROOT_DIR/result/$(basename "$result_name")" \
        "$status" "$elapsed"
}

result_has_task() {
    local result_name="$1"
    local instance="$2"
    local wcnf_file="$3"
    local allow_empty_wcnf="$4"

    "$PYTHON" - \
        "$ROOT_DIR/result/$(basename "$result_name")" \
        "$(basename "$instance")" "$wcnf_file" "$allow_empty_wcnf" <<'PY'
import csv
import os
import sys

result_path, input_file, wcnf_file, allow_empty_wcnf = sys.argv[1:]
try:
    if not os.path.exists(result_path) or os.path.getsize(result_path) == 0:
        sys.exit(1)
    with open(result_path, newline="", encoding="utf-8") as file:
        reader = csv.DictReader(file)
        required_fields = {"input_file", "wcnf_file"}
        if not required_fields.issubset(reader.fieldnames or []):
            raise ValueError("CSV is missing required columns")
        for row in reader:
            if row["input_file"] != input_file:
                continue
            if row["wcnf_file"] == wcnf_file or (
                allow_empty_wcnf == "1" and not row["wcnf_file"]
            ):
                sys.exit(0)
except (OSError, UnicodeError, csv.Error, ValueError) as error:
    print(
        "Error: Could not read result CSV {!r}: {}".format(result_path, error),
        file=sys.stderr,
    )
    sys.exit(2)

sys.exit(1)
PY
}

run_solver() {
    local instance="$1"
    local solver_script="$2"
    local result_name="$3"
    local limit="$4"
    local solver_name
    local wcnf_file
    local allow_empty_wcnf
    local run_start
    local elapsed
    local status
    local -a solver_command

    solver_name="$(basename "$solver_script" .py)"
    case "$solver_script" in
        run_E.py) wcnf_file="enhanced.wcnf" ;;
        run_I.py) wcnf_file="inaugural.wcnf" ;;
    esac
    allow_empty_wcnf=1
    if [ "$FORMULATION" = "both" ] && [ -n "$RESULT_NAME" ]; then
        allow_empty_wcnf=0
    fi

    if result_has_task "$result_name" "$instance" "$wcnf_file" "$allow_empty_wcnf"; then
        echo "Already recorded $solver_name on $(basename "$instance"); skipping."
        return 0
    else
        status=$?
        if [ "$status" -ne 1 ]; then
            return "$status"
        fi
    fi

    echo "Running $solver_name on $(basename "$instance") (limit ${limit}s)"
    solver_command=("$PYTHON" "$SOLVER_DIR/$solver_script" "$instance")
    if [ -n "$RESULT_NAME" ]; then
        solver_command+=("$RESULT_NAME")
    fi

    run_start=$SECONDS
    if (
        ulimit -v "$MEMORY_LIMIT_KB" || exit
        set -o pipefail
        PYTHONUNBUFFERED=1 timeout --signal=KILL "${limit}s" \
            "${solver_command[@]}" 2>&1 | tee "$RUN_LOG"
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
        if ! record_incomplete_result "$instance" "$result_name" "TIMEOUT" "$elapsed"; then
            echo "Error: Could not record timeout for $(basename "$instance")." >&2
            return 1
        fi
        return 0
    elif [ "$status" -eq 137 ] || grep -Eiq \
        "MemoryError|out[ -]?of[ -]?memory|memory (limit|exhausted)|cannot allocate memory|failed to allocate|insufficient memory" \
        "$RUN_LOG"; then
        echo "MEMORY LIMIT: $solver_name on $(basename "$instance")" >&2
        if ! record_incomplete_result "$instance" "$result_name" "MEMORY_LIMIT" "$elapsed"; then
            echo "Error: Could not record memory failure for $(basename "$instance")." >&2
        fi
        return 1
    else
        echo "Error (exit code $status): $solver_name on $(basename "$instance")" >&2
        return "$status"
    fi
}

FAILURES=0
echo "Found ${#INSTANCES[@]} benchmark(s); maximum total solver time is ${TIME_LIMIT}s per file."

if ! RUN_LOG="$(mktemp)"; then
    echo "Error: Could not create a temporary solver log." >&2
    exit 1
fi
trap 'rm -f -- "$RUN_LOG"' EXIT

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
