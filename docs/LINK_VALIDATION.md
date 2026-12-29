# Client-side Link selection validation

[Issue 12](https://github.com/DarrylGamroth/PipeWireAO.jl/issues/12) adds
`LinkEndpoint` and `create_link`. The helper preserves the original selection
through local submission. The caller still verifies the negotiated Link.

## Reproduce

Use an instantiated package checkout on Linux with the SDK 5 JLL. The tests
start disposable cores and synthetic NDArray endpoints.

```sh
julia --startup-file=no --project=. --threads=2 test/link.jl
julia --startup-file=no --project=. --threads=2 test/ndarray_exchange_private_core.jl
julia --startup-file=no --project=. -e 'using Pkg; Pkg.test(; julia_args=["--threads=2"])'
```

## Observed on 28 December 2026

The baseline was `main` at `31db6b9a2f675c87de8e71bc3503122d5ef21682` in
`pipewire/PipeWireAO.jl`. Tests used Julia 1.13.5, PipeWireAO_jll 5.0.0+0
and native SDK 5.0.0. The project requires Julia 1.13 and excludes LTS 1.10.
A temporary copy of the baseline plus the Link changes excluded existing
profiling work in Project.toml, the package and test entry points, stream and
NDArray filter code, and the two profile_buffer files.

- The package suite passed all 3,040 assertions, including the 74 Link checks.
  The focused checks also passed with the profiling edits present.
- The separate prepared NDArray exchange test passed 136 assertions on the
  baseline and the same 136 after switching its setup to the helper.
- The private core reused the source Node and Port IDs with different serials.
  Once the registry had processed the replacement, submission of the old
  selection through the helper raised ArgumentError with zero Link addition
  events. The generic factory accepted the old numeric IDs. A newly selected
  successor reached Paused with both ordinary and passive Links.
- The duplicate Link produced EEXIST through the proxy callback and a Core
  round-trip error. The ThreadLoop client observed Link removal after the
  endpoint owner disconnected.

These tests cover software behavior. They do not establish atomic resolution
at the server, hardware timing, or adoption by the RTC hosts.
