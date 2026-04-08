#!/bin/bash
# run_full_pipeline_extended.sh
# Full 7-experiment pipeline with eBPF tracing, pod metrics, and reporting.
#
# Experiments (in order):
#   1. Baseline (no fault)
#   2. 200ms network delay
#   3. 20% packet loss
#   4. 1mbit bandwidth cap  (+ 1MB throughput test)
#   5. 25% packet reordering
#   6. CPU stress (4 workers)  (+ sched_latency eBPF)
#   7. Chaos: loss 20% + CPU stress simultaneously
#
# Reports generated:
#   - report_extended.html  (embedded Chart.js, works offline)
#   - latency_comparison_extended.png
#   - fault_matrix.md
#   - diff_report.html
#
# Usage: sudo ./run_full_pipeline_extended.sh

set -euo pipefail

# ── SUDO-SAFE KUBECONFIG ──────────────────────────────────────
REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
export KUBECONFIG="${KUBECONFIG:-${REAL_HOME}/.kube/config}"

if [ ! -f "$KUBECONFIG" ]; then
    echo "ERROR: kubeconfig not found at ${KUBECONFIG}"
    echo "Run as the ubuntu user with sudo, not as root directly."
    exit 1
fi

# ── SET KUBECTL CONTEXT ───────────────────────────────────────
KIND_CLUSTER="${KIND_CLUSTER:-grs}"
KIND_CONTEXT="kind-${KIND_CLUSTER}"

echo "Switching kubectl context → ${KIND_CONTEXT}"
if ! kubectl config use-context "$KIND_CONTEXT" 2>/dev/null; then
    echo "ERROR: Context '${KIND_CONTEXT}' not found."
    kubectl config get-contexts 2>/dev/null || true
    kind get clusters 2>/dev/null || true
    echo "Tip: KIND_CLUSTER=<name> sudo ./run_full_pipeline_extended.sh"
    exit 1
fi

# ── VERIFY API SERVER ─────────────────────────────────────────
echo "Verifying Kubernetes API server..."
for i in $(seq 1 6); do
    kubectl cluster-info &>/dev/null && echo "✓ API server reachable." && break
    [ "$i" -eq 6 ] && { echo "ERROR: API server unreachable."; exit 1; }
    echo "  Waiting... (${i}/6)"; sleep 5
done

# ── PATHS ─────────────────────────────────────────────────────
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS="${PROJECT_ROOT}/results"
mkdir -p "$RESULTS"

exec > >(tee -a "${RESULTS}/pipeline_extended.log") 2>&1

echo ""
echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║   GRS Extended — Kubernetes eBPF Networking Fault Diagnosis     ║"
echo "╠══════════════════════════════════════════════════════════════════╣"
echo "║  Started:     $(date)"
echo "║  Cluster:     ${KIND_CLUSTER}  Context: ${KIND_CONTEXT}"
echo "║  Experiments: baseline → delay → loss → bandwidth →             ║"
echo "║               reordering → cpu_stress → chaos_combined          ║"
echo "╚══════════════════════════════════════════════════════════════════╝"

# ── STEP 1: DEPLOY ────────────────────────────────────────────
echo ""
echo "══ [1/13] Deploying Kubernetes workloads ════════════════════"
kubectl apply --validate=false -f "${PROJECT_ROOT}/deployment/web-deployment.yaml"
kubectl apply --validate=false -f "${PROJECT_ROOT}/deployment/web-service.yaml"
echo "Recreating traffic pod..."
kubectl delete pod traffic --ignore-not-found=true
kubectl apply --validate=false -f "${PROJECT_ROOT}/traffic/traffic.yaml"
echo "Waiting for pods to be Ready..."
kubectl wait --for=condition=ready pod -l app=web --timeout=120s
kubectl wait --for=condition=ready pod/traffic    --timeout=120s
echo ""; kubectl get pods -o wide; echo ""

# ── STEP 2: CONNECTIVITY CHECK ────────────────────────────────
echo "══ [2/13] Connectivity check ════════════════════════════════"
HTTP_CODE=$(kubectl exec traffic -- \
    curl -s -o /dev/null -w "%{http_code}" --max-time 10 http://web/ 2>/dev/null)
[ "$HTTP_CODE" = "200" ] && echo "✓ HTTP ${HTTP_CODE} — confirmed." || \
    { echo "ERROR: Expected 200, got ${HTTP_CODE}"; exit 1; }
WEB_IP=$(kubectl get pod -l app=web -o jsonpath='{.items[0].status.podIP}')
TRAFFIC_IP=$(kubectl get pod traffic -o jsonpath='{.status.podIP}')
echo "  Web pod IP: ${WEB_IP}   Traffic pod IP: ${TRAFFIC_IP}"

# ── STEP 3: START eBPF TRACING ────────────────────────────────
echo ""
echo "══ [3/13] Starting eBPF kernel tracers (background) ═════════"
bpftrace "${PROJECT_ROOT}/ebpf/tcp_retransmissions.bt" \
    > "${RESULTS}/retransmissions.log" 2>&1 &
RETRANS_PID=$!
bpftrace "${PROJECT_ROOT}/ebpf/packet_drops.bt" \
    > "${RESULTS}/packet_drops.log" 2>&1 &
DROPS_PID=$!
echo "  tcp_retransmit_skb  PID: ${RETRANS_PID}"
echo "  kfree_skb           PID: ${DROPS_PID}"
echo "  Waiting 3s for probes to attach..."
sleep 3

cleanup_ebpf() {
    echo ""; echo "── Stopping eBPF tracers ──"
    kill "$RETRANS_PID" 2>/dev/null || true
    kill "$DROPS_PID"   2>/dev/null || true
    wait "$RETRANS_PID" 2>/dev/null || true
    wait "$DROPS_PID"   2>/dev/null || true
    echo "   eBPF tracers stopped."
}
trap cleanup_ebpf EXIT

# ── STEP 4: BASELINE ──────────────────────────────────────────
echo ""
echo "══ [4/13] Baseline — 60s, no faults ════════════════════════"
bash "${PROJECT_ROOT}/experiments/run_baseline.sh"

# ── STEP 5: DELAY ─────────────────────────────────────────────
echo ""
echo "══ [5/13] Delay — 200ms, 60s ═══════════════════════════════"
bash "${PROJECT_ROOT}/experiments/run_delay.sh"

# ── STEP 6: LOSS ──────────────────────────────────────────────
echo ""
echo "══ [6/13] Packet loss — 20%, 60s ═══════════════════════════"
bash "${PROJECT_ROOT}/experiments/run_loss.sh"

# ── STEP 7: BANDWIDTH ─────────────────────────────────────────
echo ""
echo "══ [7/13] Bandwidth limit — 1mbit, 60s ══════════════════════"
bash "${PROJECT_ROOT}/experiments/run_bandwidth.sh"

# ── STEP 8: REORDERING ────────────────────────────────────────
echo ""
echo "══ [8/13] Packet reordering — 25%, 60s ══════════════════════"
bash "${PROJECT_ROOT}/experiments/run_reordering.sh"

# ── STEP 9: CPU STRESS ────────────────────────────────────────
# Note: run_cpu_stress.sh starts its OWN sched_latency bpftrace instance
echo ""
echo "══ [9/13] CPU stress — 4 workers, 60s ══════════════════════"
bash "${PROJECT_ROOT}/experiments/run_cpu_stress.sh"

# ── STEP 10: CHAOS COMBINED ───────────────────────────────────
echo ""
echo "══ [10/13] Chaos: loss 20% + CPU stress, 60s ════════════════"
bash "${PROJECT_ROOT}/experiments/run_chaos_combined.sh"

# ── Stop eBPF tracers ─────────────────────────────────────────
echo ""
echo "── Stopping eBPF tracers ──"
kill "$RETRANS_PID" 2>/dev/null || true
kill "$DROPS_PID"   2>/dev/null || true
wait "$RETRANS_PID" 2>/dev/null || true
wait "$DROPS_PID"   2>/dev/null || true
trap - EXIT
sleep 2

# ── STEP 11: SUMMARY ──────────────────────────────────────────
echo ""
echo "══ [11/13] Results summary ══════════════════════════════════"
echo ""
echo "── Latency CSV results ──"
for exp in baseline delay loss bandwidth reordering cpu_stress chaos_combined; do
    FILE="${RESULTS}/${exp}.csv"
    if [ -f "$FILE" ]; then
        STATS=$(tail -n +2 "$FILE" | grep -v timeout | \
            awk -F',' '{s+=$2; n++; if($2>m) m=$2}
            END{printf "n=%-3d  mean=%.4fs  max=%.4fs", n, s/n, m}')
        echo "  ${exp}.csv  →  ${STATS}"
    else
        echo "  ${exp}.csv  →  NOT FOUND (experiment may have been skipped)"
    fi
done

echo ""
echo "── Throughput (bandwidth experiment) ──"
if [ -f "${RESULTS}/bandwidth_throughput.csv" ]; then
    tail -n +2 "${RESULTS}/bandwidth_throughput.csv" | \
        awk -F',' '$2>0{s+=$2;n++} END{
            if(n>0) printf "  Mean: %.0f B/s (%.1f KB/s)  Samples: %d  Cap: ~125 KB/s\n",s/n,s/n/1024,n
            else print "  No throughput data (1mb.bin missing from web pod)"}'
fi

echo ""
echo "── eBPF kernel events ──"
RETRANS_COUNT=$(grep -c "RETRANSMIT" "${RESULTS}/retransmissions.log" 2>/dev/null || echo 0)
DROP_COUNT=$(grep -v "^TIME\|^Tracing\|^$\|\[eBPF\]\|^===" "${RESULTS}/packet_drops.log" 2>/dev/null | grep -c "[0-9]" || echo 0)
SCHED_COUNT=$(grep -v "^TIME\|^Tracing\|^$\|\[eBPF\]\|^===" "${RESULTS}/sched_latency.log" 2>/dev/null | grep -c "[0-9]" 2>/dev/null || echo 0)
echo "  TCP retransmissions:  ${RETRANS_COUNT} events"
echo "  Packet drops:         ${DROP_COUNT} events"
echo "  Scheduler events:     ${SCHED_COUNT} events (sched_latency.log)"

echo ""
echo "── eBPF boundary markers ──"
grep "^=== EXPERIMENT:" "${RESULTS}/retransmissions.log" 2>/dev/null | \
    awk '{printf "  %s %s %s\n",$3,$4,$5}' || echo "  (no markers found)"

# ── STEP 12: REPORTS ──────────────────────────────────────────
echo ""
echo "══ [12/13] Generating reports ═══════════════════════════════"

bash "${PROJECT_ROOT}/generate_report_extended.sh"

python3 "${PROJECT_ROOT}/plot_results_extended.py" 2>/dev/null && \
    echo "  ✓ Extended plot → ${RESULTS}/latency_comparison_extended.png" || \
    echo "  (plot skipped — install: sudo apt install python3-matplotlib -y)"

bash "${PROJECT_ROOT}/generate_fault_matrix.sh"

# ── STEP 13: DIFF REPORT ──────────────────────────────────────
echo ""
echo "══ [13/13] Generating regression diff report ════════════════"
bash "${PROJECT_ROOT}/generate_diff_report.sh" && \
    echo "  ✓ Diff report → ${RESULTS}/diff_report.html" || \
    echo "  (diff report failed — python3 required)"

echo ""
echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║  Pipeline complete: $(date)"
echo "║  Results: ${RESULTS}/"
echo "╠══════════════════════════════════════════════════════════════════╣"
echo "║  View reports:"
echo "║"
echo "║  Option A — Python HTTP server (recommended for VM):"
echo "║    python3 -m http.server 8080 --directory ${RESULTS}"
echo "║    Windows browser: http://<VM_IP>:8080/report_extended.html"
echo "║"
echo "║  Option B — Direct file access:"
echo "║    Copy the results/ folder to Windows and open report_extended.html"
echo "║    The HTML is fully self-contained (Chart.js embedded inline)."
echo "║"
echo "║  Files:"
echo "║    report_extended.html     — full interactive dashboard"
echo "║    diff_report.html         — regression comparison"
echo "║    fault_matrix.md          — cause→kernel→app table"
echo "║    latency_comparison_extended.png — static chart"
echo "╚══════════════════════════════════════════════════════════════════╝"
echo ""
ls -lh "${RESULTS}/" | grep -v "^total"

# ── OPTIONAL: Sync results to observability stack ─────────────
if command -v docker &>/dev/null &&    kubectl get pods -n monitoring -l app=grs-exporter &>/dev/null 2>&1; then
    echo ""
    echo "── Syncing results to Prometheus exporter ──"
    bash "${PROJECT_ROOT}/scripts/sync_results.sh" 2>/dev/null &&         echo "  ✓ Results synced — Grafana will update within 15s" ||         echo "  (sync skipped — run: bash scripts/sync_results.sh)"
fi
