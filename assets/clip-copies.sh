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
#   copies CAPW FLOORW MAXH TALL MAXPAGE   (cliphist list lines on stdin)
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
#   strips ID H    full-resolution strips of a tall entry, 2048 rows each:
#     /tmp/caelestia-clip-strip-ID-K.png, then /tmp/caelestia-clip-strips-ID
#     holding the count; prints "strips ID N".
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

if [ "$mode" = strips ]; then
    id=$1 h=$2 s=2048
    f=$d/caelestia-clip-preview-$id.png
    m=$d/caelestia-clip-strips-$id
    if [ -s "$m" ]; then
        echo "strips $id $(cat "$m")"
        exit 0
    fi
    [ -s "$f" ] && command -v vips >/dev/null || exit 1
    w=$(vipsheader -f width "$f" 2>/dev/null) || exit 1
    n=$(((h + s - 1) / s))
    k=0
    # One process per strip, all at once: a PNG only decodes top to bottom, so
    # each one reads down to its own rows and stops; run side by side the
    # whole set takes about as long as the lowest strip (0.9s for 13 strips of
    # a 5120x26303 capture), where one after another took 7s.
    while [ $k -lt $n ]; do
        top=$((k * s))
        rows=$((h - top < s ? h - top : s))
        o=$d/caelestia-clip-strip-$id-$k.png
        t=$d/caelestia-clip-strip-$id-$k.part$$.png
        (vips extract_area "$f" "$t[compression=1]" 0 $top "$w" $rows 2>/dev/null && mv -f "$t" "$o"; rm -f "$t") &
        k=$((k + 1))
    done
    wait
    k=0
    while [ $k -lt $n ]; do
        [ -s "$d/caelestia-clip-strip-$id-$k.png" ] || exit 1
        k=$((k + 1))
    done
    t=$m.part$$
    echo $n >"$t" && mv -f "$t" "$m"
    echo "strips $id $n"
    exit 0
fi

[ "$mode" = copies ] || exit 2
capw=$1 floorw=$2 maxh=$3 tall=$4 maxpage=$5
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
    # height at that width); RREAL: smaller than the source. TALL: a page.
    # TW TH: the thumbnail Qt would cut (scale so the SHORT side is 96, what
    # PreserveAspectCrop asks for), TREAL: smaller than the source.
    set -- $(awk -v w="$w" -v h="$h" -v capw="$capw" -v floorw="$floorw" -v maxh="$maxh" -v tall="$tall" -v maxpage="$maxpage" 'BEGIN {
        istall = (h / w > tall && h > maxh)
        cap = istall ? capw : (capw < maxh * w / h ? capw : maxh * w / h)
        fl = istall ? 0 : (floorw < cap ? floorw : cap)
        x = cap < w ? cap : w
        rw = int((fl > x ? fl : x) + 0.5)
        if (istall && int(rw * h / w + 0.5) > maxpage)
            rw = int(maxpage * w / h)
        rh = int(h * rw / w + 0.5)
        r = 96 / w > 96 / h ? 96 / w : 96 / h
        print rw, rh, (rw < w ? 1 : 0), istall, int(w * r + 0.5), int(h * r + 0.5), (r < 1 ? 1 : 0)
    }')
    rw=$1 rh=$2 rreal=$3 istall=$4 tw=$5 tht=$6 treal=$7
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
    if [ "$istall" = 1 ]; then
        # A page: its top, square. The row shows the top of a scrolling
        # capture -- where it starts, the part you recognise -- and the reader
        # opens on that same top (see ClipBody.isTall).
        vips thumbnail "$src" "$t" 96 --height 96 --crop low 2>/dev/null && mv -f "$t" "$th"
    elif [ "$treal" = 1 ]; then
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
