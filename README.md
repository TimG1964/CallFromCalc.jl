# CallFromODS.jl

Call Julia from LibreOffice Calc worksheet formulas.

- [`CallFromODS.jl/`](CallFromODS.jl/): the Julia package and its native add-in. **Start with its [README](CallFromODS.jl/README.md).**
- [`docs/`](docs/): the design plan, per-phase results, and the [security model](docs/security.md).
- [`experiments/`](experiments/): probes and end-to-end test harnesses. They drive LibreOffice through its bundled Python, are used only for testing, and are never shipped.

Adapted in part from [CallFromExcel.jl](https://github.com/PGS62/CallFromExcel.jl) by Philip Swannell. MIT licence: see [LICENSE](LICENSE).
