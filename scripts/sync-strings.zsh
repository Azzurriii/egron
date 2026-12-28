#!/bin/zsh
# Brings Resources/Localizable.xcstrings in line with the code. New strings are added without translations. Strings the
# code no longer uses are marked stale, so their translations can be reused before they are deleted.
# With --check it changes nothing and fails if the catalog is behind.
set -euo pipefail

root=${0:A:h:h}
catalog=$root/Resources/Localizable.xcstrings
scratch=$root/.build/strings
extracted=$scratch/extracted

cd $root
mkdir -p $extracted
swift build --quiet --scratch-path $scratch \
    -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc $extracted

# A deleted source file leaves its strings behind.
for data in $extracted/*.stringsdata(N); do
    [[ -e $(plutil -extract source raw -o - $data) ]] || rm $data
done

updated=$scratch/Localizable.xcstrings
cp $catalog $updated
arguments=()
for data in $extracted/*.stringsdata; do arguments+=(--stringsdata $data); done
xcrun xcstringstool sync $updated $arguments

if [[ ${1:-} == --check ]]; then
    if ! cmp -s $catalog $updated; then
        diff $catalog $updated | head -40 || true
        print -u2 "The string catalog is out of date. Run scripts/sync-strings.zsh and translate the new strings."
        exit 1
    fi
else
    cp $updated $catalog
fi
