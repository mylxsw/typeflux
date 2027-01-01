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

mode="${TYPEFLUX_BUILDBERTH:-1}"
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

# Plain, untracked files may be build inputs. Keep those builds local unless
# the caller adds the new source to the index (git add -N also works).
if ! changes=$(git --no-optional-locks status --porcelain --untracked-files=normal); then
    echo 'Typeflux: could not check Git status. Running in the current checkout.' >&2
    exec "$@"
fi
untracked_or_unmerged='(^|[[:cntrl:]])(\?\?|DD|AU|UD|UA|DU|AA|UU) '
if [[ "$changes" =~ $untracked_or_unmerged ]]; then
    echo 'Typeflux: worktree has untracked files or unresolved conflicts. Running in the current checkout.' >&2
    exec "$@"
fi

# Git status can omit these paths even when their on-disk contents differ.
hidden_input='(^|[[:cntrl:]])[a-zS] '
if ! indexed=$(LC_ALL=C git ls-files -v) || [[ "$indexed" =~ $hidden_input ]]; then
    echo 'Typeflux: Git index hides local changes or cannot be inspected. Running in the current checkout.' >&2
    exec "$@"
fi

berth_args=(run --project typeflux --profile swiftpm-make --swift --keep .build)
if [[ "$mode" == helper && -z "$changes" ]]; then
    snapshot_option=path
else
    if [[ $(git config --bool core.sparseCheckout) == true ]]; then
        echo 'Typeflux: sparse checkouts require a native build. Running in the current checkout.' >&2
        exec "$@"
    fi
    # Keep clean and edited builds in one pool so .build is reused across edits.
    snapshot_option=worktree
    berth_args+=(--worktree)
fi
help_option="(^|[[:cntrl:]])[[:blank:]]+-{1,2}${snapshot_option}([[:space:]]|$)"
if ! run_help=$(buildberth run --help 2>&1) || [[ ! "$run_help" =~ $help_option ]]; then
    echo "Typeflux: BuildBerth does not advertise --$snapshot_option. Running in the current checkout." >&2
    exec "$@"
fi

if [[ "$snapshot_option" == path ]]; then
    # Package.swift enumerates Tests even when SwiftPM only builds the helper.
    berth_args+=(--path Package.swift --path Package.resolved --path Sources --path Packages
                 --path Tests --path scripts/swift_protobuf_cache.py --path scripts/swiftpm-git/git)
fi

# Run the full command under the slot lock, including test discovery and execution.
if command -v python3 >/dev/null 2>&1; then
    set -- python3 ./scripts/swift_protobuf_cache.py "$@"
fi
exec buildberth "${berth_args[@]}" -- "$@"
