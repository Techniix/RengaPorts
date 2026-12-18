#!/bin/sh
# Copyright 2026, Renga contributors. Distributed under the terms of the
# MIT License.
#
# intel_microcode: removes the microcode files the post-install script
# copied to system/non-packaged/data/firmware/intel-ucode (the ones listed
# in .intel_microcode there). Others in that folder are kept. On an update,
# this runs for the old package before the new one's post-install script.

to="$(finddir B_SYSTEM_NONPACKAGED_DATA_DIRECTORY)/firmware/intel-ucode"
list="$to/.intel_microcode"

[ -f "$list" ] || exit 0
while IFS= read -r name; do
	case "$name" in
		""|*/*|.*) continue ;;
	esac
	rm -f "$to/$name"
done < "$list"
rm -f "$list"
rmdir "$to" 2>/dev/null
sync
exit 0
