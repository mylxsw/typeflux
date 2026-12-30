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

mode="${TYPEFLUX_BUILDBERTH:-}"
if [[ -n "${CI:-}" || ( "$mode" != 1 && "$mode" != helper ) ]]; then
    exec "$@"
fi

if [[ "$mode" == helper && ( "$operation" != build ||
    "${SWIFT_BUILD_PRODUCT:-}" != TypefluxChatWindowHelper ) ]]; then
    echo 'Typeflux: the BuildBerth helper scope requires a TypefluxChatWindowHelper build. Running in the current checkout.' >&2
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

berth_args=(run --project typeflux --profile swiftpm-make --swift --keep .build)
if [[ "$mode" == helper ]]; then
    path_option='(^|[[:cntrl:]])[[:blank:]]+-{1,2}path([[:blank:]]|$)'
    if ! run_help=$(buildberth run --help 2>&1) || [[ ! "$run_help" =~ $path_option ]]; then
        echo 'Typeflux: BuildBerth does not advertise --path. Running in the current checkout.' >&2
        exec "$@"
    fi
    # Package.swift enumerates Tests even when SwiftPM only builds the helper.
    berth_args+=(--path Package.swift --path Package.resolved --path Sources --path Packages
                 --path Tests --path scripts/swift_protobuf_cache.py --path scripts/swiftpm-git/git)
fi

# Run the full command under the slot lock, including test discovery and execution.
if command -v python3 >/dev/null 2>&1; then
    set -- python3 ./scripts/swift_protobuf_cache.py "$@"
fi
exec buildberth "${berth_args[@]}" -- "$@"
