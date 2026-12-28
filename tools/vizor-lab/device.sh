#!/bin/bash
# Run the five synthetic workloads in an installed Vizor Lab benchmark app.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
device=${1:?Pass the paired iPhone name or identifier}
app=${2:?Pass the Vizor Lab bundle identifier}
if [[ "$app" != *.hinokiwallet ]]; then
    echo 'Expected the separate Vizor Lab .hinokiwallet bundle.' >&2
    exit 2
fi
domain=(--timeout 25 --device "$device" --domain-type appDataContainer --domain-identifier "$app")
cache=Library/Caches/prover-b2-416-20
mkdir -p runs
root=$(mktemp -d "$PWD/runs/bench.XXXXXXXX")
echo "Saving proofs in $root"
cargo build --locked --release --bin vizor-lab

for workload in sapling pay2 pay5 ironwood orchard; do
    tag="lab-$workload-$(date +%s)-$$"
    dir="$root/$workload"
    mkdir "$dir"
    # The original Lab shell forwards a fixed-length packet to Hinoki2.
    # Only the NUL-padded workload name is used by this benchmark.
    printf '%s' "$workload" > "$dir/selector"
    truncate -s 9202 "$dir/selector"
    printf '{"LAB_RUN":"%s","LAB_MODE":"20","LAB_ORDER":"2","LAB_COLD":"no","LAB_DAMAGE":"no","LAB_DELAY":"100"}\n' \
        "$tag" > "$dir/lab-run.json"
    xcrun devicectl device copy to "${domain[@]}" --source "$dir/selector" \
        --destination Documents/ledger416.bin > "$dir/transfer.log"
    xcrun devicectl device copy to "${domain[@]}" --source "$dir/lab-run.json" \
        --destination Documents/lab-run.json >> "$dir/transfer.log"
    xcrun devicectl device process launch --timeout 22 --terminate-existing \
        --device "$device" "$app" > "$dir/launch.log"

    for attempt in {1..20}; do
        sleep 8
        report="$dir/event-$attempt.json"
        xcrun devicectl device copy from "${domain[@]}" --source "Documents/lab-$tag.json" \
            --destination "$report" >> "$dir/transfer.log"
        stage=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["events"][-1]["stage"] if d["tag"] == sys.argv[2] else "failed: wrong launch")' "$report" "$tag")
        case "$stage" in
            'Proof ready for the Mac') break ;;
            failed*) echo "$workload $stage" >&2; exit 1 ;;
        esac
    done
    if [[ "$stage" != 'Proof ready for the Mac' ]]; then
        echo "$workload did not complete. Last stage was $stage" >&2
        exit 1
    fi
    xcrun devicectl device copy from "${domain[@]}" --source "$cache/$workload" \
        --destination "$dir/proofs" >> "$dir/transfer.log"
    cargo run --quiet --locked --release --bin vizor-lab -- "$dir/proofs" "$workload"
done
