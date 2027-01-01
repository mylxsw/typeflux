# Focused test validation

Complete all implementation and self-review, then run one validation pass for
changed behavior and its affected callers/dependencies. Do not test after each
edit or automatically run the entire suite before a PR. On failures, fix and
retry only failed methods or the smallest containing suite. Coverage replaces
plain validation for the same scope. Performance work may declare a focused
before/after comparison.

```bash
make test SUITE="LLMRouterTests RequestRetryTests"
make test FILTER="LLMRouterTests/testCompleteRoutesToOpenAI"
make test-plan SUITE="LLMRouterTests" # build/discover; no execution
make coverage SUITE="LLMRouterTests"
python3 scripts/test_groups.py --suite LLMRouterTests --suite RequestRetryTests
python3 scripts/test_groups.py --filter 'OverlayTransitionTests/reopeningCaptions' --skip-build
```

Each repeated suite or filter must match actual discovery. Filters are regexes
against discovered IDs, combined by union; an optional resource group intersects
that selection. Suite names are exact and include nested suites. Empty scopes,
unknown suites, invalid or unmatched filters fail; they never fall back to all
tests. A scope covering the entire discovered inventory also requires explicit
full mode. `make test` without `FILTER` or `SUITE` fails before building.

The agent chooses the functional scope after reading changed code and its
callers. A matching filename alone is not sufficient for shared services. Record
the change-to-suite mapping in the PR, including UI/integration checks when
relevant. Resource classification does not infer affected tests automatically.

Full testing is opt-in. State the reason and scope before executing it:

```bash
make test-full REASON="explicitly requested cross-feature regression"
make coverage-full REASON="explicitly requested full coverage"
python3 scripts/test_groups.py --full --reason 'explicit regression request'
```

Unfiltered `swift test`, `swift test --enable-code-coverage`, and full iOS/UI
commands must follow the same announced opt-in policy. The reason flag makes
intent explicit; it cannot verify whether an agent actually announced the run.

## Local BuildBerth cache

With BuildBerth (`95ad917` or compatible) on `PATH`, `make build`, `make test`
and `make test-plan` use the `swiftpm-make` pool by default. Compatible
worktrees share the same pool before and after edits. Focused testing requires
Python 3.11 or newer on `PATH`.

```bash
make build SWIFT_BUILD_PRODUCT=TypefluxChatWindowHelper SWIFT_JOBS=2
make test SUITE=AskCalculatorNumberTests SWIFT_JOBS=2
```

BuildBerth snapshots the on-disk contents of tracked files and retains
`.build` in its exclusive slot. To include a new file, use `git add -N` or
stage it. A cache hit can reuse compilation and test discovery. Each
`make test` still executes the selected tests. Use `buildberth status` to
inspect slots.

For clean checkouts that primarily build `TypefluxChatWindowHelper`, select its
smaller snapshot for that invocation. This requires BuildBerth `95ad917` or
later with repeatable `--path` support.

```bash
make build TYPEFLUX_BUILDBERTH=helper SWIFT_BUILD_PRODUCT=TypefluxChatWindowHelper SWIFT_JOBS=2
```

The helper scope uses one slot across compatible worktrees. It includes the
SwiftPM manifests, lockfile, sources and resources, local packages, the test
directory read by the root manifest, and the Protobuf wrapper and Git shim.
With indexed edits, the helper command uses the same full worktree pool as
the default build. Older BuildBerth binaries and other products or test
commands in helper mode fall back to the current checkout.

The small helper snapshot has its own pool. On Mac Pro the helper snapshot
shrank from 538 MiB to 69 MiB, but retaining both kinds of populated slot added
about 985 MiB in the previous helper workload. Use the default mode for all
builds and tests to share one pool. The new worktree pool is separate from
any earlier commit-based pool.

When Python 3 is available, this entry also shares the Git objects for the
`Sources/protobuf/protobuf` submodule. The first successful SwiftPM checkout
downloads Protobuf normally and seeds a versioned cache under
`${BUILDBERTH_HOME:-$HOME/.buildberth}/typeflux-protobuf-v1`. A previously
populated slot can also seed it. A new slot on the same volume can reuse those
objects when its SwiftPM pin and Protobuf gitlink match. Each slot checks out its
own files. Cache preparation verifies the objects and adds hard links, so it
uses time and metadata space even when only one slot runs.

Missing, incompatible or damaged entries leave dependency setup to SwiftPM.
To reclaim the cache, remove its directory when no Typeflux BuildBerth commands
are running. Existing checkouts keep their object links. BuildBerth slot
pruning manages the slots separately.

Use `TYPEFLUX_BUILDBERTH=0` (or direct `swift build`) for checkout-local
`.build`, including when reusing a warm native build or relying on ignored
local inputs. The wrapper also builds in the current checkout when `CI` is
nonempty, BuildBerth or the needed snapshot capability is missing, Git status
fails, or the checkout has untracked files, merge conflicts, or files marked
skip-worktree or assume-unchanged. The default worktree snapshot also falls
back for sparse checkouts. BuildBerth
and compiler failures propagate with their original diagnostics. Dev app bundling, release, coverage and iOS
commands continue to use their existing local paths.

## Broader scopes and discovery

| Command | Selection |
| --- | --- |
| `make test-unit` | Tests without recognized shared-state, storage, process, network or timer markers |
| `make test-integration` | Main actor, shared localization and AppKit state, filesystem, SQLite, keychain, URLSession, process and timers |
| `make test-benchmark` | Synthetic benchmarks; enables `TYPEFLUX_SEARCH_BENCH=1` |
| `make test-screen-capture` | Capture service and window policies using synthetic displays and frames |
| `make test-groups` | Build/audit discovery and list group sizes and suite assignments |
| `make test-scripts` | Python script tests, without building Swift |

These are explicit broad selections, not the default for an ordinary task.
Select suites by the behaviors they exercise.
For script changes, select the relevant Python unittest modules rather than
running unrelated Swift tests.

`scripts/test_groups.py` reports **total command wall time**, including input
verification, build/discovery, process startup and execution. Known suite names
automatically compile only their reviewed test/fixture source closure in the
separate `TypefluxFocusedTests` target. The ordinary `TypefluxTests` target and
production targets stay intact; switching back does not discard the complete
test target's compilation. No dependency closure is inferred from regexes.

| Build profile | Reviewed test/fixture files | Selection |
| --- | ---: | --- |
| calculator | 2 | Recognition, evaluation, lexing and number/format suites |
| scroll | 3 | Vertical/directional stitching with synthetic pages |
| retry | 2 | Request retry and connection timeout suites |

```bash
make test SUITE="AskCalculatorDetectionTests AskCalculatorLexerTests"
python3 scripts/test_groups.py --profile scroll --filter 'ScrollStitcherTests/testFramesJoin'
python3 scripts/test_groups.py --suite LLMRouterTests --rebuild
python3 scripts/test_groups.py --suite LLMRouterTests --swiftpm
```

An explicit profile is a build boundary; every suite/filter must match within it.
Profile-only commands select that profile's suites. Automatic compact builds
apply only when every explicit suite has a reviewed profile and there are no
additional regex/group/full/coverage scopes. Unknown suites use ordinary sources.
Review/update profile fixtures when dependencies change; compilation failures
never silently broaden execution. Filters using the old `TypefluxTests` prefix
also match equivalent focused-target IDs. Counts describe the active build's
inventory, not necessarily the whole project.

The runner locks its preparation/execution and verifies source, manifest, lockfile,
local-package/dependency, toolchain, build-environment and artifact fingerprints.
Unchanged builds reuse discovery metadata and launch the native macOS runners.
Every invocation executes the selected tests again; passing results are never
cached. File fingerprints use contents and inode/size/mtime/ctime, so restoring a
source's modification time does not bless changed contents. Changes made during
build/testing invalidate the result. Removed/corrupt cache or changed products
force preparation again. Environment values are hashed, not written to cache;
runtime/provider credentials are removed from test-tool subprocess environments.

`--rebuild` refreshes preparation. `--skip-build` on the native path requires a
matching verified build. `--swiftpm` retains the ordinary complete-source path;
coverage and unsupported platforms use that path too. Direct runners depend on
macOS/Xcode layout, with explicit compatibility mode for other setups. Avoid raw
`swift test --skip-build` after a compact build: it bypasses scope/freshness checks.
`--jobs 4` limits build jobs, not workers. `--plan` executes no tests.

Classification uses source markers at file granularity, with extensions and
nested suites taking the strongest resource group. Mixed files are conservative.
Markers in comments may over-classify; dependencies hidden behind helpers are
not inferred. Actual discovery is audited: empty discovery, unsupported targets
or IDs, and suites without source mappings fail. Counts are test methods;
parameterized cases may execute more than once.

## Parallel execution and shared state

The runner uses sequential phases against one build directory:

1. Audited CPU-heavy XCTest suites use up to four native worker processes, each
   running a batch of methods. Actual XCTest counts must match selection;
   unlike one process per method, process startup is paid once per worker.
2. Audited pure Swift Testing suites use one native helper with `--parallel`.
3. All remaining suites execute serially and preserve `.exclusiveUIState`.

The initial reviewed registry covers synthetic scroll stitching and calculator
recognition, lexing and numeric formatting. Calculator error messages and format
labels read localization through production helpers, so their suites stay serial.
Unknown suites default to serial. Review shared state in both fixtures and called production code when adding or
changing a suite in `PARALLEL_SUITES`. Resource group names alone are not proof of
isolation. Shared-state markers always override the registry. Discovered method signatures
that disagree with the registered framework fall back to serial execution with
both frameworks enabled, so a framework migration cannot silently drop tests.

`--workers N` limits batched XCTest processes only; it does not bound Swift Testing
concurrency. `--serial` provides a same-scope baseline or diagnostic mode.
Coverage explicitly builds an instrumented test executable with the native SwiftPM
backend, then discovers and runs tests with `--skip-build`. Swift 6.4 discovery can
otherwise replace it with an uninstrumented executable and leave no `codecov`
profile even when all tests pass. The report uses that same backend and artifact
path. Ordinary focused tests keep their existing runner and build backend.
Coverage uses one serial phase to preserve one profile. Execution stops on the
first failing phase, reports failure and never automatically retries; later
phases must be reported as unexecuted when applicable.

Do not run simultaneous local SwiftPM/UI commands against the same `.build` or
desktop. `.exclusiveUIState` protects only one process; different macOS CI runners
have isolated desktops and may run resource groups concurrently.

## CI and performance work

The macOS job runs `unit` and `integration` on one runner on pull requests.
Both groups execute even when the first reports a failure, and they can reuse
the same verified build. A collaborator can also rerun the job with
`@autotest`. The iOS and shared-chat job uses `@autotest`. Each macOS group
audits the complete discovered inventory. Synthetic benchmarks stay opt-in.

`make test-screen-capture` runs the synthetic capture service and window-policy
suites. The same tests run in the integration group. Verify changes to real
desktop capture manually on a Mac with Screen Recording permission.

Grouping shortens local feedback by selecting fewer tests. A cold Swift build
still compiles the application target. Compare measured execution times
separately from cold compilation before splitting package targets or adding
more workers.

For further runtime optimization, start with the slow tests reported by the test
runner. Replace unconditional waits with completion signals or bounded condition
polling where behavior permits. Keep timeout/cancellation tests that exercise
real deadlines, and run benchmarks in stable environments.

`ConnectionTestSupport.runWithTimeout` accepts a sleep function, following the
existing `RequestRetry` test seam. Its timeout test triggers the timer immediately
and asserts the requested 30-second duration and cancellation of the operation.
This removes a measured 30-second wait from each full run while retaining the
production deadline. The default sleep still uses `Task.sleep`.

## Historical measurements before removal of macOS visual tests

On 2026-10-14, Swift 6.4 on an arm64 Mac with 16 GiB RAM discovered:

| Group | Suites | Test methods |
| --- | ---: | ---: |
| unit | 164 | 1,866 |
| integration | 76 | 667 |
| ui | 499 | 4,021 |
| benchmark | 1 | 1 |

The warm unit group's execution stage took 50.58 seconds, including test-process
startup. One serial full run took 1,016.75 seconds: XCTest reported 3,790 methods,
17 skips, and zero failures; Swift Testing reported 2,765 methods with one real
screen capture failure.
Its focused retry received ScreenCaptureKit's permission rejection. After adding
the explicit native-capture entry, the normal window-policy suite passed with
that case disabled; native capture still needs working system permission on
this machine. The connection timeout case dropped from 30.006 seconds to less
than 0.01 seconds. These are local samples, not CI timing guarantees.

## Focused execution measurements

The earlier resource-group runner validated 36 synthetic scroll stitching methods with
four XCTest workers in 14.98 seconds (execution phase including runner startup).
The same methods reported 30.58 seconds in a serial baseline, excluding startup.
Seven selected Swift Testing methods passed in a separate 1.86-second phase;
selection included one parameterized method filter to check method-level scope.

After fixing pixel fixtures and retaining AppKit RGB semantics, the three alpha
reader methods and five Overlay rendering methods passed in a 44.21-second
execution phase. Build/discovery was 34.31 seconds. The caption transition method
took 29.40 seconds; its baseline samples were 40.58 seconds with a failed transient
frame assertion and 27.93 seconds passing in the earlier full-run log. These
samples do not establish a stable end-to-end UI speedup. A standalone debug scan
of 921,600 alpha samples took 0.240 seconds through AppKit and 0.091 seconds through
the new reader, with every sample and the accumulated values matching. This
measures the alpha hotspot, not window rendering or animation settling.

No full Swift/iOS/coverage run was performed for this focused-runner update.
Production compilation still covers the monolithic app target. Compact profiles
now reduce test-module compilation; further production compile reduction needs
a separately scoped extraction of pure feature modules with their own targets; the existing shared-chat package already has its own
independent scope. Measure cold build, discovery, test execution and retries
separately before choosing that structural change.

## Total command wall time after preparation changes

Measurements on the same local Mac use an external monotonic timer around the
whole command, including Python startup, verification, compilation/discovery,
runner startup, execution and final input/product verification. Every selected
method executes again on cache hits. No passing results are reused.

| Scope | Previous complete command | New preparation/rebuild and execution | Verified cache hit and execution |
| --- | ---: | ---: | ---: |
| Calculator recognition/lexing/numbers, 14 methods | 65.99s | 14.95s | 0.91s |
| Alpha reader and Overlay, 8 methods | 59.47s | 38.69s | 30.81s |

A neutral comment was temporarily added to the Overlay test file to force a
source change in both build modes. Building/discovering the same five Overlay
methods without executing them took 37.23s with complete test sources and 10.65s
with the compact closure. The temporary edit was removed and the restored source
was rebuilt and validated. This isolates test-module preparation costs.

The batched native scroll run passed 36 methods in four processes: 8.22s execution,
26.98s total with preparation. The retry profile passed 17 methods, 14.61s total.
All four profile closures have been compiled and exercised. The XCTest-only
profile exposed Swift Testing's empty-library exit (69); discovery now accepts
that specific empty result and still audits the combined inventory. Other errors
remain failures, never triggers for a full-suite retry.

Early first-use samples were slower: calculator 70.48s and scroll 83.50s before
native cold discovery was added; first creation of the UI target/cache was 67.81s.
These setup samples are retained to avoid presenting cache-hit latency as cold
latency. A completely fresh checkout still needs production/dependency compilation
and initial fingerprinting. Different compact closures can also require linking
and discovery again. Timings are local samples under variable machine load,
not universal latency guarantees. Python 3.11+ and the inspected macOS/Xcode
runner layout are required by the native cache path; `--swiftpm` is the explicit
compatibility option.

Focused Python verification covers the runner, cache/profile behavior, Makefile
and coverage orchestration. Current runtime/profile line coverage is 95.3%/95.8%;
ordinary test selection/orchestration coverage was 92.4%. UI assertions, production
animation durations and production timeout behavior remain unchanged. The test
slowdown uses 2x production motion instead of 4x; both direction/intermediate-frame
assertions passed in the restored-source and verified-cache measurements.
