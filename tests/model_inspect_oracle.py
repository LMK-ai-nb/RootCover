"""Check model inspection against exact quadratic values and derivatives."""

import json
import random
import subprocess
from fractions import Fraction
from itertools import product
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SEED = 72083


def expression(coefficients):
    monomials = ("x^2", "x*y", "y^2", "x", "y", "1")
    terms = [
        f"({coefficient})*({term})"
        for coefficient, term in zip(coefficients, monomials)
        if coefficient
    ]
    return " + ".join(terms) or "0"


def evaluate(coefficients, x, y):
    xx, xy, yy, vx, vy, constant = coefficients
    value = xx*x*x + xy*x*y + yy*y*y + vx*x + vy*y + constant
    derivative_x = 2*xx*x + xy*y + vx
    derivative_y = xy*x + 2*yy*y + vy
    return value, (derivative_x, derivative_y)


def encloses(number, bounds):
    low, high = bounds
    return (low is None or Fraction(low) <= number) and (
        high is None or number <= Fraction(high)
    )


def exact_rank(rows):
    for (a, b), (c, d) in product(rows, repeat=2):
        if a*d - b*c:
            return 2
    return int(any(a or b for a, b in rows))


def source_model(coefficients, mode, axes):
    model = {"version": 1, "mode": mode, "variables": ["x", "y"], "box": axes}
    if mode == "roots":
        model["equations"] = [expression(row) for row in coefficients]
    else:
        model["constraints"] = [
            {"expression": expression(row), "range": [-1, 1]}
            for row in coefficients
        ]
        model["formula"] = {"at_least": {"count": 2, "of": [0, 1, 2]}}
    return model


def review_models(cases):
    driver = """import { run_review } from './dist/engine.js';
import { readFileSync } from 'node:fs';
for (const line of readFileSync(0, 'utf8').trim().split('\\n')) {
  console.log(run_review(line));
}
"""
    requests = []
    for index, (coefficients, mode, axes) in enumerate(cases):
        query = {"version": 1, "anchor": [axis[index % 2] for axis in axes]}
        requests.append({
            "version": 1,
            "operation": "inspect",
            "model": json.dumps(source_model(coefficients, mode, axes)),
            "query": json.dumps(query),
        })
    process = subprocess.run(
        ["node", "--input-type=module", "-e", driver],
        input="\n".join(map(json.dumps, requests)) + "\n",
        cwd=ROOT,
        encoding="utf-8",
        capture_output=True,
        check=True,
        timeout=60,
    )
    reports = [json.loads(line) for line in process.stdout.splitlines()]
    assert len(reports) == len(cases)
    return reports


def verify_case(case, report):
    coefficients, mode, axes = case
    assert report["kind"] == "rootcover.model_inspection"
    assert len(report["atoms"]) == len(coefficients)
    grids = [
        [Fraction(low) + (Fraction(high)-Fraction(low))*i/8 for i in range(9)]
        for low, high in axes
    ]
    point_checks = 0
    atom_checks = 0
    decided_checks = 0
    for x, y in product(*grids):
        rows = []
        conditions = []
        for expression_coefficients, atom in zip(coefficients, report["atoms"]):
            value, gradient = evaluate(expression_coefficients, x, y)
            rows.append(gradient)
            condition = value == 0 if mode == "roots" else -1 <= value <= 1
            conditions.append(condition)
            for field in ("natural_range", "range", "centered_range"):
                assert encloses(value, atom[field]), (case, field, x, y, atom)
            assert len(atom["gradient"]) == 2
            for slope, bound in zip(gradient, atom["gradient"]):
                assert encloses(slope, bound["slope"]), (case, x, y, bound)
            if atom["truth"] != "unknown":
                assert (atom["truth"] == "true") == condition, (case, x, y, atom)
            atom_checks += 1
        if report["truth"] != "unknown":
            formula_holds = all(conditions) if mode == "roots" else sum(conditions) >= 2
            assert (report["truth"] == "true") == formula_holds, (case, x, y, report)
            decided_checks += 1
        bounds = report["rank"]
        assert bounds["verified_lower"] <= exact_rank(rows) <= bounds["structural_upper"], (
            case, x, y, bounds,
        )
        point_checks += 1
    return point_checks, atom_checks, decided_checks


def main():
    generator = random.Random(SEED)
    weights = [0, 0, 0, -3, -2, -1, 1, 2, 3]
    boxes = [
        ([-0.75, 0.5], [-0.25, 1]), ([0, 1], [-1, 0]),
        ([-2, -1], [1, 2]), ([0.125, 0.25], [0.125, 0.5]),
    ]
    cases = []
    for index in range(128):
        mode = "roots" if index % 2 == 0 else "feasibility"
        rows = 2 if mode == "roots" else 3
        coefficients = [[generator.choice(weights) for _ in range(6)] for _ in range(rows)]
        cases.append((coefficients, mode, boxes[index % len(boxes)]))
    reports = review_models(cases)
    counts = [verify_case(case, report) for case, report in zip(cases, reports)]
    exact_points, exact_atoms, decided_checks = map(sum, zip(*counts))
    evidence = {
        "seed": SEED,
        "models": len(cases),
        "exact_points": exact_points,
        "exact_atom_checks": exact_atoms,
        "exact_rank_checks": exact_points,
        "decided_formula_point_checks": decided_checks,
        "passed": True,
    }
    artifacts = ROOT / "artifacts"
    artifacts.mkdir(exist_ok=True)
    (artifacts / "model-inspection-oracle.json").write_text(
        json.dumps(evidence, indent=2) + "\n", encoding="utf-8",
    )
    print(json.dumps(evidence))


if __name__ == "__main__":
    main()
