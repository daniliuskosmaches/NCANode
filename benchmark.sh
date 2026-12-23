#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
CONTAINER="${NCANODE_CONTAINER:-ncanode-ncanode-1}"
BASE_URL="${BASE_URL:-http://localhost:14579}"
RESULTS_DIR="${RESULTS_DIR:-$ROOT/benchmark-results}"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
RUN_DIR="$RESULTS_DIR/run_$TIMESTAMP"

mkdir -p "$RUN_DIR"

log() { echo "[benchmark] $*"; }

bytes_to_mb() {
    awk -v b="$1" 'BEGIN { printf "%.1f", b / 1048576 }'
}

log "=== NCANode benchmark ($TIMESTAMP) ==="
log "Container: $CONTAINER"
log "Base URL:  $BASE_URL"
log "Results:   $RUN_DIR"

# --- 1. Verify server cert (user GOST512 .p12 via volume) ---
log ""
log "--- Certificate check ---"
CERT_RESP=$(curl -sf -X POST "$BASE_URL/xml/sign" \
    -H "Content-Type: application/json" \
    -d '{"xml":"<root>cert-check</root>","signers":[{}]}') || {
    echo "ERROR: NCANode not reachable or signing failed" >&2
    exit 1
}
echo "$CERT_RESP" | head -c 400 > "$RUN_DIR/cert_check.json"
if echo "$CERT_RESP" | grep -q 'gostr34102015'; then
    log "OK: GOST 2015 signature (user cert from keys/cert.p12)"
else
    log "WARN: unexpected signature algorithm in response"
fi

# --- 2. Image / artifact sizes ---
log ""
log "--- Application size ---"
{
    echo "docker_image:"
    docker images ncanode --format '  tag={{.Tag}} size={{.Size}}' 2>/dev/null || true
    echo "jar_file:"
    ls -lh "$ROOT"/build/libs/*.jar 2>/dev/null | awk '{print "  "$9" "$5}' || echo "  (jar not built locally)"
    echo "cert_p12:"
    ls -lh "$ROOT"/keys/cert.p12 2>/dev/null | awk '{print "  "$9" "$5}' || true
} | tee "$RUN_DIR/app_size.txt"

# --- 3. Baseline container resources ---
log ""
log "--- Baseline resources (idle) ---"
docker stats --no-stream --format \
    'mem={{.MemUsage}} cpu={{.CPUPerc}} net={{.NetIO}} block={{.BlockIO}}' \
    "$CONTAINER" 2>/dev/null | tee "$RUN_DIR/baseline_stats.txt" || true

MEM_LIMIT=$(docker inspect "$CONTAINER" --format '{{.HostConfig.Memory}}' 2>/dev/null || echo "0")
if [ "$MEM_LIMIT" = "0" ]; then
    MEM_LIMIT_HUMAN="unlimited"
else
    MEM_LIMIT_HUMAN="$(bytes_to_mb "$MEM_LIMIT") MB"
fi
echo "memory_limit: $MEM_LIMIT_HUMAN" | tee -a "$RUN_DIR/baseline_stats.txt"

# --- 4. Start resource sampling during load test ---
STATS_FILE="$RUN_DIR/docker_stats_timeseries.csv"
echo "timestamp,mem_usage,mem_limit,mem_pct,cpu_pct,net_io,block_io" > "$STATS_FILE"

log ""
log "--- Starting docker stats sampler (1s interval) ---"
(
    while true; do
        line=$(docker stats --no-stream --format '{{.MemUsage}}|{{.MemPerc}}|{{.CPUPerc}}|{{.NetIO}}|{{.BlockIO}}' "$CONTAINER" 2>/dev/null || echo "N/A|N/A|N/A|N/A|N/A")
        IFS='|' read -r mem_usage mem_pct cpu_pct net_io block_io <<< "$line"
        echo "$(date -Iseconds),$mem_usage,$MEM_LIMIT_HUMAN,$mem_pct,$cpu_pct,$net_io,$block_io"
        sleep 1
    done
) >> "$STATS_FILE" &
STATS_PID=$!

cleanup() {
    kill "$STATS_PID" 2>/dev/null || true
}
trap cleanup EXIT

# --- 5. Run k6 load test ---
log ""
log "--- Running k6 (light + heavy scenarios) ---"
K6_OUT="$RUN_DIR/k6_summary.txt"
cd "$ROOT"
k6 run script.js 2>&1 | tee "$K6_OUT"
K6_EXIT=${PIPESTATUS[0]}

sleep 2
kill "$STATS_PID" 2>/dev/null || true
wait "$STATS_PID" 2>/dev/null || true

# --- 6. Post-load snapshot ---
log ""
log "--- Post-load resources ---"
docker stats --no-stream --format \
    'mem={{.MemUsage}} cpu={{.CPUPerc}}' \
    "$CONTAINER" 2>/dev/null | tee "$RUN_DIR/postload_stats.txt" || true

# --- 7. Parse peak CPU/RAM from timeseries ---
log ""
log "--- Peak resources during test ---"
python3 - "$STATS_FILE" "$RUN_DIR/peaks.txt" <<'PY'
import csv, re, sys
stats_file, out_file = sys.argv[1], sys.argv[2]
rows = []
with open(stats_file) as f:
    reader = csv.DictReader(f)
    for row in reader:
        if row.get('cpu_pct', 'N/A') == 'N/A':
            continue
        cpu = float(row['cpu_pct'].replace('%', '').strip() or 0)
        mem_m = re.match(r'([\d.]+)([MGT]i?B)', row.get('mem_usage', ''))
        mem_val = 0.0
        if mem_m:
            val, unit = float(mem_m.group(1)), mem_m.group(2)
            mult = {'B': 1, 'KiB': 1024, 'MiB': 1024**2, 'GiB': 1024**3,
                    'KB': 1000, 'MB': 1e6, 'GB': 1e9}.get(unit, 1)
            mem_val = val * mult
        rows.append((cpu, mem_val, row))

if not rows:
    with open(out_file, 'w') as f:
        f.write('no samples collected\n')
    sys.exit(0)

peak_cpu = max(r[0] for r in rows)
peak_mem = max(r[1] for r in rows)
avg_cpu = sum(r[0] for r in rows) / len(rows)
avg_mem = sum(r[1] for r in rows) / len(rows)

def fmt_mem(b):
    return f"{b/1024/1024:.1f} MiB"

lines = [
    f"samples={len(rows)}",
    f"peak_cpu={peak_cpu:.1f}%",
    f"avg_cpu={avg_cpu:.1f}%",
    f"peak_mem={fmt_mem(peak_mem)}",
    f"avg_mem={fmt_mem(avg_mem)}",
]
text = '\n'.join(lines)
with open(out_file, 'w') as f:
    f.write(text + '\n')
print(text)
PY

log ""
log "--- Summary ---"
cat "$RUN_DIR/app_size.txt"
echo ""
cat "$RUN_DIR/peaks.txt" 2>/dev/null || true
echo ""
log "Full results in: $RUN_DIR"
log "k6 exit code: $K6_EXIT"

exit "$K6_EXIT"
