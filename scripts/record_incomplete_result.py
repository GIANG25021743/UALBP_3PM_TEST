import argparse
import csv
import os


def read_dimensions(input_path):
    with open(input_path, "r", encoding="utf-8") as file:
        for line in file:
            line = line.strip()
            if line and not line.startswith("c"):
                return map(int, line.split())
    raise ValueError("No instance header found in {!r}".format(input_path))


def result_row(kind, input_path, solver, elapsed, status):
    inputfile = os.path.basename(input_path)
    if kind in ("sat", "inc_2025", "cpsat"):
        fields = [
            "Inputfile", "n", "m", "c", "variables", "clauses",
            "besvalue", "time", "status"
        ]
        n, m, c = read_dimensions(input_path)
        row = dict.fromkeys(fields, "")
        row.update({
            "Inputfile": inputfile,
            "n": n,
            "m": m,
            "c": c,
            "time": elapsed,
            "status": status,
        })
    elif kind == "maxsat":
        fields = [
            "Inputfile", "n", "m", "c", "variables", "clauses",
            "besvalue", "time", "status", "wcnf_file", "cost", "model_size",
            "encoding_time_seconds", "solve_time_seconds", "encoder_output"
        ]
        n, m, c = read_dimensions(input_path)
        row = dict.fromkeys(fields, "")
        row.update({
            "Inputfile": inputfile,
            "n": n,
            "m": m,
            "c": c,
            "time": elapsed,
            "status": status,
            "wcnf_file": "",
            "cost": "",
            "model_size": "",
            "encoding_time_seconds": "",
            "solve_time_seconds": elapsed,
            "encoder_output": (
                "Memory limit reached before the solver could write its result."
                if status == "MEMORY_LIMIT"
                else "Timed out before the solver could write its result."
            ),
        })
    elif kind == "ilp":
        fields = [
            "Inputfile", "solver", "n", "m", "c", "variables",
            "constraints", "bestvalue", "time", "status"
        ]
        n, m, c = read_dimensions(input_path)
        row = {
            "Inputfile": inputfile,
            "solver": solver,
            "n": n,
            "m": m,
            "c": c,
            "variables": "",
            "constraints": "",
            "bestvalue": "",
            "time": elapsed,
            "status": "TIME_LIMIT" if status == "TIMEOUT" else status,
        }
    return fields, row


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "kind", choices=("sat", "maxsat", "ilp", "cpsat", "inc_2025")
    )
    parser.add_argument("input_path")
    parser.add_argument("result_path")
    parser.add_argument("status", choices=("TIMEOUT", "MEMORY_LIMIT"))
    parser.add_argument("elapsed")
    parser.add_argument("--solver", default="")
    args = parser.parse_args()

    fields, row = result_row(
        args.kind, args.input_path, args.solver, args.elapsed, args.status
    )
    result_path = os.path.abspath(args.result_path)
    exists = os.path.exists(result_path) and os.path.getsize(result_path) > 0
    if exists:
        with open(result_path, "r", newline="", encoding="utf-8") as file:
            reader = csv.DictReader(file)
            if reader.fieldnames != fields:
                raise ValueError(
                    "Unexpected CSV columns in {!r}: {!r}".format(
                        result_path, reader.fieldnames
                    )
                )
            for existing in reader:
                if existing.get("Inputfile", existing.get("input_file")) == (
                    row.get("Inputfile", row.get("input_file"))
                ) and (args.kind != "ilp" or existing.get("solver") == args.solver):
                    return

    os.makedirs(os.path.dirname(result_path), exist_ok=True)
    with open(result_path, "a", newline="", encoding="utf-8") as file:
        writer = csv.DictWriter(file, fieldnames=fields)
        if not exists:
            writer.writeheader()
        writer.writerow(row)


if __name__ == "__main__":
    main()
