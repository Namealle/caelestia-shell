#!/bin/sh
# The clipboard picker's picture files, made once per entry, outside the shell.
#
# Qt cannot decode a PNG at a smaller size: sourceSize only scales the result,
# after the WHOLE file has been decoded. Measured 2026-11-25 on his history: a
# 96px row thumbnail of a 5120x2160 screenshot cost 42ms, of a 5120x26303
# scrolling capture 886ms (and a 538MB buffer) -- every time, on Qt's one
# image thread, with every other row queued behind it. So the shell is handed
# files that are already the size it draws them at, and decodes them in ~1ms.
#
#   copies CAPW FLOORW MAXH   (cliphist list lines on stdin)
#     For each entry, newest first:
#       /tmp/caelestia-clip-preview-ID.png  the picture itself (cliphist decode)
#       /tmp/caelestia-clip-reader-ID.png   the reader's copy, EXACTLY
#                                           Clipboard.readerDecodeWidth wide
#       /tmp/caelestia-clip-thumb-ID.png    the row's, exactly the size Qt makes
#                                           of a 96x96 PreserveAspectCrop request
#     and prints "done ID" when the thumbnail (written last) is in place.
#     A copy that would not be smaller than its source is a symlink to it, so
#     every url always resolves; without vips both are.
#
# The numbers must stay the formula Clipboard.readerImageWidth uses: a copy one
# pixel off is resampled again by Qt on every draw (it does not fail, it blurs).
# ClipInvariants logs a body whose decoded copy is not the width it asked for.
#
# Every file is written under a temporary name and moved into place, so a
# reader never sees half a PNG.

d=/tmp
mode=$1
shift

[ "$mode" = copies ] || exit 2
capw=$1 floorw=$2 maxh=$3
havevips=$(command -v vips)

# Make the two copies of one entry. Runs in the background, one per entry.
copies() {
    id=$1 w=$2 h=$3
    f=$d/caelestia-clip-preview-$id.png
    r=$d/caelestia-clip-reader-$id.png
    th=$d/caelestia-clip-thumb-$id.png
    if [ -z "$w" ] || [ -z "$havevips" ]; then
        ln -sf "$f" "$r"
        ln -sf "$f" "$th"
        echo "done $id"
        return
    fi
    # RW RH: the reader copy (RW = readerImageWidth, RH = Qt's qRound of the
    # height at that width); RREAL: smaller than the source.
    # TW TH: the thumbnail Qt would cut (scale so the SHORT side is 96, what
    # PreserveAspectCrop asks for), TREAL: smaller than the source.
    set -- $(awk -v w="$w" -v h="$h" -v capw="$capw" -v floorw="$floorw" -v maxh="$maxh" 'BEGIN {
        cap = capw < maxh * w / h ? capw : maxh * w / h
        fl = floorw < cap ? floorw : cap
        x = cap < w ? cap : w
        rw = int((fl > x ? fl : x) + 0.5)
        rh = int(h * rw / w + 0.5)
        r = 96 / w > 96 / h ? 96 / w : 96 / h
        print rw, rh, (rw < w ? 1 : 0), int(w * r + 0.5), int(h * r + 0.5), (r < 1 ? 1 : 0)
    }')
    rw=$1 rh=$2 rreal=$3 tw=$4 tht=$5 treal=$6
    if [ "$rreal" = 1 ]; then
        t=$d/caelestia-clip-reader-$id.part$$.png
        vips thumbnail "$f" "$t[compression=1]" "$rw" --height "$rh" --size force 2>/dev/null && mv -f "$t" "$r"
        rm -f "$t"
    fi
    [ -s "$r" ] || ln -sf "$f" "$r"
    # The thumbnail from the reader copy when there is one: a tenth of the
    # pixels to read, and it is already a good average of the source.
    src=$f
    [ "$rreal" = 1 ] && [ ! -L "$r" ] && src=$r
    t=$d/caelestia-clip-thumb-$id.part$$.png
    if [ "$treal" = 1 ]; then
        vips thumbnail "$src" "$t" "$tw" --height "$tht" --size force 2>/dev/null && mv -f "$t" "$th"
    fi
    rm -f "$t"
    [ -s "$th" ] || ln -sf "$f" "$th"
    echo "done $id"
}

# cliphist one line at a time (its database is not one to open from several
# processes at once), then the copies side by side: a 26000-row capture takes
# ~2s to shrink and must not hold up the rows behind it.
while IFS= read -r l; do
    id=${l%%	*}
    case $id in '' | *[!0-9]*) continue ;; esac
    f=$d/caelestia-clip-preview-$id.png
    if [ -e "$d/caelestia-clip-thumb-$id.png" ] && [ -s "$f" ]; then
        echo "done $id"
        continue
    fi
    if [ ! -s "$f" ]; then
        t=$f.part$$
        printf '%s' "$l" | cliphist decode >"$t" && mv -f "$t" "$f"
        rm -f "$t"
        [ -s "$f" ] || { echo "done $id"; continue; }
    fi
    dims=$(printf '%s' "$l" | sed -nE 's/.*\[\[ binary data .* ([0-9]+)x([0-9]+) \]\]$/\1 \2/p')
    # shellcheck disable=SC2086
    copies "$id" $dims &
done
wait
