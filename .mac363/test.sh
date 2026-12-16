set -eu
source .mac363/env.sh
cd "$area/work/vendor/sill"
for name in "$@"; do
  if bash Tests/checks/"$name"/run.sh > "$area/logs/$name.log" 2>&1; then
    echo "PASS $name"
    tail -3 "$area/logs/$name.log"
  else
    echo "FAIL $name"
    tail -30 "$area/logs/$name.log"
    exit 1
  fi
done
