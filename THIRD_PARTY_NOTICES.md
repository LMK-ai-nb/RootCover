# Sources and dependencies

0.5 feasible-set sessions reference IBEX COV/search-state and IntervalRootFinding iterable-search concepts (docs/SESSIONS.md). Covering-trace storage and verification are independently implemented; no upstream code is copied or linked, and the format does not claim COV interoperability.

Copyright for the independent RootCover implementation: 2026 李明坤 / LMK-ai-nb.
Original source is MIT. AI assisted implementation, research, tests and documentation;
the maintainer remains responsible for understanding and reviewing the work.

The imported packages are from MoonBit core and this project. The standard library
is Apache-2.0 and provides additional notices for adapted code. The tracked
`third_party/MoonBit-core-LICENSE.txt` and `third_party/MoonBit-core-NOTICE.txt`
are copies from `moonbitlang/core` 0.10.17+093cb8f9c, one of the toolchains used
for compatibility checks. The JavaScript build copies RootCover's MIT license and
the active toolchain's unmodified core `LICENSE` and `NOTICE` into `dist/licenses/`
and `web/licenses/`. Each directory also records the core source URL, exact core
version, and compiler version in `sources.json`. The solver uses local assets,
without runtime dependencies from npm or Python.
Playwright/Chromium is an optional test tool, not a runtime dependency.

Interval arithmetic, forward-mode automatic differentiation, the Krawczyk operator
and branch-and-bound region search are established methods. RootCover does not
claim their invention and is not a source-code port of the projects below.

- [IntervalRootFinding.jl documentation](https://juliaintervals.github.io/IntervalRootFinding.jl/latest/): conceptual reference for root-region statuses and interval root solving. MIT license actually read on 2026-11-11. No solver implementation copied; the reference adapter uses documented mathematical examples and independently constructed models.
- [IBEX documentation](https://ibex-lib.readthedocs.io/en/latest/): conceptual reference for interval contractors and system solving; upstream repository LGPL-3.0. No code or fixtures copied.
- [Luna-Flow/floating](https://github.com/Luna-Flow/floating), Apache-2.0: related arbitrary-precision and interval arithmetic. No import or source-code reuse.
- [CAIMEOX/mbmath](https://github.com/CAIMEOX/mbmath), Apache-2.0: related arbitrary-precision numerical methods. No import or source-code reuse.

The Python oracle is independently written using the Python standard library's
Fraction and AST modules. Its inputs use a recorded seed and synthetic data. All
three application examples are synthetic; no operator, laboratory, customer or
production adoption is claimed. Native HTML/CSS/SVG assets are created in this
repository. Generic engineering conventions do not import old project business
implementations; see `docs/ORIGIN.md` for the relationship to earlier work.

Version 0.2 adds independently implemented interval set inversion (SIVIA), following established concepts documented in IBEX and the 2016 paper linked in docs/PAVING.md. No source code or data from either is copied; neither algorithmic novelty nor full IBEX compatibility is claimed.

Version0.3 adds independently implemented elementary interval series/remainder bounds, interval Newton and HC4-style forward/backward propagation. Concept references and actual Julia functional baseline are documented in docs/BASELINE.md and docs/NONLINEAR.md. No Julia/IBEX implementation is linked or ported.

mpmath1.3.0 is a BSD-3-Clause validation-only dependency (requirements-dev.txt), used for independent100-digit function/derivative checks. It is not redistributed or imported by the solver runtime. Julia1.13.3, IntervalRootFinding0.7.2 (MIT) and JSON3 1.14.4 are separate local reference tools under ignored work, not package dependencies. Actual reference JSON and the independently written adapter are included for regression.

Version0.4: positive constraint composition and minimum-satisfaction hulls are independently implemented. Concept references include Codac (LGPL-3.0), IBEX (LGPL-3.0) and IntervalConstraintProgramming.jl (MIT); no upstream solver implementation is copied, linked or ported. Our count is minimum predicates satisfied, not Codac's maximum violations parameter. BFS and scale-aware branching reference documented established techniques; they are not claimed as new algorithms. dReal (Apache-2.0) and RealPaver (MIT) are landscape references, not runtime dependencies. Sources and audited scope: docs/LANDSCAPE_2026-11-13.md.
