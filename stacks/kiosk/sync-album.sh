#!/bin/sh
# Sourced by the UGI iCloud archive job while its session lock is held.
# Only Display is exported to FolderFrame; Cache holds the downloaded stills.
sync_kiosk() (
    provider=parameter
    album="Photo Frame"
    kiosk=/kiosk
    cache=$kiosk/Cache
    display=$kiosk/Display

    albums=$(icloud --mfa-no-auto-push --library PrimarySync --list-albums </dev/null) || exit 1
    if ! printf '%s\n' "$albums" | grep -Fxq -- "$album"; then
        log "$album album is not available yet."
        exit 2
    fi

    work=$(mktemp -d "$state/kiosk-list.XXXXXX") || exit 1
    trap 'rm -rf "$work"' EXIT
    mkdir "$work/empty" || exit 1
    mkdir -p "$cache" "$display" || exit 1

    kiosk_download() {
        icloud --mfa-no-auto-push --library PrimarySync --album "$album" \
            --folder-structure none --file-match-policy name-id7 \
            --size original --skip-videos --skip-live-photos "$@" </dev/null
    }

    # An empty scratch directory makes icloudpd list the complete album even
    # when the actual cache already contains most photos.
    kiosk_download --directory "$work/empty" --only-print-filenames > "$work/paths" || exit 1
    while IFS= read -r path; do
        case "$path" in
            "$work/empty/"*) name=${path#"$work/empty/"} ;;
            *) log 'Unexpected album listing; keeping the previous display.'; exit 1 ;;
        esac
        case "$name" in
            ''|.*|*/*) log 'Invalid album filename; keeping the previous display.'; exit 1 ;;
        esac
        printf '%s\n' "$name"
    done < "$work/paths" > "$work/names" || exit 1
    sort -u "$work/names" > "$work/selection" || exit 1

    kiosk_download --directory "$cache" || exit 1
    # Validate that every selected photo is available before updating Display.
    while IFS= read -r name; do
        if [ ! -f "$cache/$name" ] || [ ! -s "$cache/$name" ]; then
            log 'Album download incomplete; keeping the previous display.'
            exit 1
        fi
    done < "$work/selection"

    # Add new files first, then unlink removed album members from Display only.
    # The independent archive and cached originals are untouched.
    rm -f "$display/.kiosk-pending" || exit 1
    while IFS= read -r name; do
        if [ "$cache/$name" -ef "$display/$name" ]; then
            continue
        fi
        ln "$cache/$name" "$display/.kiosk-pending" || exit 1
        mv -f "$display/.kiosk-pending" "$display/$name" || exit 1
    done < "$work/selection"
    for path in "$display"/*; do
        [ -f "$path" ] || continue
        name=${path##*/}
        if ! grep -Fxq -- "$name" "$work/selection"; then
            rm -- "$path" || exit 1
        fi
    done
    log "$album album synchronized ($(wc -l < "$work/selection" | tr -d ' ') photos)."
)
