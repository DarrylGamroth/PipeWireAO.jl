# Queued object info on SDK 5

[PipeWireAO.jl #13](https://github.com/DarrylGamroth/PipeWireAO.jl/issues/13)
and [MediaSession #112](https://github.com/DarrylGamroth/pipewireao-rtc/issues/112)
were checked on 29 December 2026. The binding started at `9120346` in
`pwaojl-13` on `codex/owned-info-13`. Separate binding and SDK checkouts
contained profiling edits. The test used a clean source archive of
[SDK 5 with the parameter clear fix](https://github.com/DarrylGamroth/PipeWireAO/commit/287ae45fce7786a2876a11b6eff5b0d714648d77)
and an isolated copy of [RTC at 69b92781](https://github.com/DarrylGamroth/pipewireao-rtc/tree/69b92781d478040310dfb55be9448f1a391d83d8).
The RTC substitution below was local to verification.

## Event parity

All 259 object assertions passed in each of three configurations.

1. The original RTC implementation established the baseline.
2. At each RTC merge, the original and shared functions received the same
   previous value and raw delta. The test compared the concrete type and
   every field with `isequal`, then returned the shared result to the owner.
3. Replacing the entire local merge block in `src/media_session/objects.jl`
   with `const _merge_info = PipeWireAO.merge_info` exercised the binding alone.

The [queued decision tests](https://github.com/DarrylGamroth/pipewireao-rtc/blob/69b92781d478040310dfb55be9448f1a391d83d8/test/media_session_events.jl)
covered transient Node errors, Port direction changes, delayed events after
ID reuse, Client property deletion, Factory identity changes, Link admission,
invalid or cleared Format and first failure through retirement. RTC rejected
the event changing output Node 1 to 99 before merging. The shared snapshot
retains the first endpoints, so this check belongs on each raw event.

The [callback comparison](https://github.com/DarrylGamroth/pipewireao-rtc/blob/69b92781d478040310dfb55be9448f1a391d83d8/benchmark/media_session_events.jl)
passed all 66 assertions. It also confirmed the expected differences from
native tracking. For Node and Port, supplied user/sequence pairs (99, 41)
and (88, 51) survive merging. Native tracking reports (1, 0) and (2, 0).
A direction change reaches the owner while the native tracker keeps the first
direction. The binding's existing tracker and listener paths are separate
from the [owner-side merger](../src/merge_info.jl).

| Shared merger in RTC | Assertions passed |
| --- | ---: |
| Private-core discovery, cancellation, faults and cleanup | 108 |
| Acquisition, host and process lifecycle | 38, 182, 22 |
| Transport, including bounded queue and cancellation | 163 |
| Allocation and snapshot checks | 80 |

## Callback and drain costs

On `rtc` the worker service admitted CPUs 1–7. CPU 2 ran one Julia thread
with normal scheduling. The RTC benchmark delivered 2,048 state-only Node
events per batch after seeding three properties and one descriptor. The
2,049th event triggered the queue limit. The independent byte limit was
4 MiB. Each time is the median of 21 batch averages after warm-up.

| Measured operation | µs per event | Julia bytes allocated per event | Peak retained queue bytes |
| --- | ---: | ---: | ---: |
| Raw callback and staging | 0.688 | 1,424 | 360,616 |
| Native tracking and immediate snapshot staging | 19.868 | 5,344 | 1,271,928 |
| Dequeue only | 0.601 | 1,120 | — |
| Dequeue and merge | 0.605 | 1,120 | — |

For the two drain measurements, refill the queue outside the timed section
using the same raw callback. Start each batch with the seeded NodeInfo.
The control uses `combine = (_, delta) -> delta`. The other run uses
`combine = merge_info`.

```julia
function drain_nodes(queue, current, combine::F) where {F}
    while queue.count != 0
        event = S.next_event!(queue)::S.ObjectUpdated{NodeInfo}
        current = combine(current, event.info)
    end
    return current
end
```

The merged result shared the initial parameter vector and dictionary by
identity. Both drains include the queue's per-event size accounting.
Allocation is the final batch's Julia allocation divided by event count.
Retained size uses `Base.summarysize(queue)` at capacity including the
overflow marker. These measurements cover software control-loop work.
They exclude server delivery, native heap usage and per-frame execution.

## Reproduction

Use Julia 1.13.5 on Linux x86-64. Project compatibility excludes Julia
1.10 LTS. Follow the [native setup](https://github.com/DarrylGamroth/PipeWireAO/blob/287ae45fce7786a2876a11b6eff5b0d714648d77/docs/review/parameter-clear.md).
Set `sdk` to the absolute install prefix. Use the General and
DarrylGamrothRegistry registries. From the binding root run

```sh
work=$(mktemp -d)
mkdir -p "$work/depot/artifacts"
export JULIA_DEPOT_PATH="$work/depot:$HOME/.julia:"
printf '619e9d3b458ffa48cdec0006d252bb6f6098ea9b = "%s"\n' "$sdk" \
    > "$work/depot/artifacts/Overrides.toml"
export PIPEWIREAO_PREFIX="$sdk"
export PIPEWIREAO_MODULE_DIR="$sdk/lib/pipewire-ao-5.0"
export PIPEWIREAO_SPA_PLUGIN_DIR="$sdk/lib/spa-ao-5.0"
export PIPEWIREAO_CONFIG_DIR="$sdk/share/pipewire-ao"
export PIPEWIREAO_TEST_LIBRARY="$sdk/lib/libpipewire-ao-5.0.so"
julia +release --startup-file=no --project=. -e \
    'using Pkg; Pkg.instantiate(); Pkg.test(; julia_args=["--threads=2"])'
```

The native path check resolved to the patched library. All 3,088 package
assertions passed across 93 summaries, including the 48 new
[merge assertions](../test/merge_info.jl). The focused tracker and merge
suites also passed 204 assertions on the published 5.0.0+0 artifact.

For RTC, follow its [comparison setup](https://github.com/DarrylGamroth/pipewireao-rtc/blob/69b92781d478040310dfb55be9448f1a391d83d8/docs/validation/media-session-events-20261229.md#verification-and-reproduction)
in a disposable RTC tree. Point the temporary project's PipeWireAO source
directly at this binding checkout, keeping the SDK override above. Run the
object selector before and after substitution, then the lifecycle and
allocation selectors and the benchmark. The corrected SDK also passed
a separate managed callback check for Node, Port and Device. With matching
counter values, both paths agreed through one parameter, an unrelated
property update, two clears and repopulation. The [queued example](../README.md)
ran on a self core against a registry-bound Node.
