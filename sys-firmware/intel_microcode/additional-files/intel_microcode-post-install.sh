#!/bin/sh
# Copyright 2026, Renga contributors. Distributed under the terms of the
# MIT License.
#
# intel_microcode: copies the packaged microcode where Renga's boot loader
# reads it, system/non-packaged/data/firmware/intel-ucode (the loader reads
# the system package only, not this one). The kernel applies a file at the
# next boot only if its header, checksum and processor signature match.
#
# A file already there that this package did not put there (one copied by
# hand) is kept. The names of the files copied are listed in .intel_microcode
# in that folder; the pre-uninstall script removes those again.

from="$(finddir B_SYSTEM_DATA_DIRECTORY)/firmware/intel-ucode"
to="$(finddir B_SYSTEM_NONPACKAGED_DATA_DIRECTORY)/firmware/intel-ucode"
list="$to/.intel_microcode"

[ -d "$from" ] || exit 0
mkdir -p "$to" || exit 1

: > "$list.new" || exit 1
for file in "$from"/*; do
	[ -f "$file" ] || continue
	name="${file##*/}"
	if [ -e "$to/$name" ] && ! grep -qxF "$name" "$list" 2>/dev/null; then
		echo "intel_microcode: keeping $to/$name, not from this package"
		continue
	fi
	cp "$file" "$to/$name.new" && mv "$to/$name.new" "$to/$name" \
		&& echo "$name" >> "$list.new"
done
mv "$list.new" "$list"
sync
exit 0
