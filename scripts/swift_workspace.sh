#!/bin/bash
set -euo pipefail

operation="$1"
shift

case "$operation" in
    build)
        set -- swift build
        if [[ -n "${SWIFT_BUILD_PRODUCT:-}" ]]; then
            set -- "$@" --product "$SWIFT_BUILD_PRODUCT"
        fi
        ;;
    test)
        set -- python3 ./scripts/test_groups.py "$@"
        ;;
    *) echo "Unsupported Swift workspace command: $operation" >&2; exit 2 ;;
esac
if [[ -n "${SWIFT_JOBS:-}" ]]; then
    set -- "$@" --jobs "$SWIFT_JOBS"
fi

if [[ "${TYPEFLUX_BUILDBERTH:-}" != 1 || -n "${CI:-}" ]]; then
    exec "$@"
fi

if ! command -v buildberth >/dev/null 2>&1; then
    echo 'Typeflux: BuildBerth is unavailable on PATH. Running in the current checkout.' >&2
    exec "$@"
fi

# A snapshot only contains committed files. Build locally when there are edits.
if ! changes=$(git --no-optional-locks status --porcelain --untracked-files=normal); then
    echo 'Typeflux: could not check Git status. Running in the current checkout.' >&2
    exec "$@"
fi
if [[ -n "$changes" ]]; then
    echo 'Typeflux: worktree has uncommitted changes. Running in the current checkout.' >&2
    exec "$@"
fi

# Run the full command under the slot lock, including test discovery and execution.
if command -v python3 >/dev/null 2>&1; then
    set -- python3 ./scripts/swift_protobuf_cache.py "$@"
fi
exec buildberth run --project typeflux --profile swiftpm-make --swift --keep .build -- "$@"
