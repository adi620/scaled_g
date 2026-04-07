# Kubernetes eBPF Networking Observability Project — v2

Diagnoses networking failures in Kubernetes using **eBPF kernel tracing**.
Chain: **Network Fault → Kernel Event → Application Impact**

---

## Architecture

```
Traffic Pod → Kubernetes Service → Web Pod (nginx) → Linux Network Stack → eBPF Tracing
```

---

## What's New in v2

| Feature | Description |
|---|---|
| **eBPF boundary markers** | Every experiment writes timestamped `=== EXPERIMENT: name START/END ===` lines into all log files — events can now be attributed to the correct experiment |
| **Bandwidth throughput test** | `run_bandwidth.sh` runs a parallel download of a 1MB file alongside latency measurement, making the 1mbit cap visible in `bandwidth_throughput.csv` |
| **sched_latency.bt** | New eBPF probe using `tracepoint:sched:sched_stat_runtime` — captures CPU scheduling delays (the correct kernel signal for CPU stress) into `sched_latency.log` |
| **Chaos scenario** | `run_chaos_combined.sh` injects 20% packet loss + CPU stress simultaneously — the most realistic production failure mode |
| **Diff report** | `generate_diff_report.sh` compares current results against a stored reference run and highlights regressions >10% |
| **Pod metrics** | All experiments sample `kubectl top pods` every 5s into `pod_metrics_<experiment>.csv` |
| **Offline-capable HTML** | Report tries to download Chart.js and embed it inline — works on headless VMs with no browser access |

---

## Requirements

```bash
sudo apt install docker.io kubectl kind bpftrace stress-ng python3-pip -y
pip3 install matplotlib pandas --break-system-packages
```

---

## Quick Start

```bash
git clone https://github.com/adi620/GRS-Project.git
cd GRS-Project
sudo ./run_full_pipeline_extended.sh
```

---

## Experiments (7 total)

| # | Experiment | Fault | Duration | Key Output |
|---|---|---|---|---|
| 1 | Baseline | None | 60s | `baseline.csv` |
| 2 | Delay | tc netem delay 200ms | 60s | `delay.csv` |
| 3 | Packet Loss | tc netem loss 20% | 60s | `loss.csv`, retransmissions in log |
| 4 | Bandwidth | tc tbf rate 1mbit | 60s | `bandwidth.csv`, `bandwidth_throughput.csv` |
| 5 | Reordering | tc netem reorder 25% | 60s | `reordering.csv` |
| 6 | CPU Stress | stress-ng --cpu 4 | 60s | `cpu_stress.csv`, `sched_latency.log` |
| 7 | Chaos | loss 20% + stress-ng | 60s | `chaos_combined.csv`, `chaos_pod_metrics.csv` |

---

## eBPF Probes

| Probe | File | Captures |
|---|---|---|
| `kprobe:tcp_retransmit_skb` | `retransmissions.log` | TCP retransmit events with src/dst IPs |
| `tracepoint:skb:kfree_skb` | `packet_drops.log` | Packet drops with reason code (82=tc netem) |
| `tracepoint:sched:sched_stat_runtime` | `sched_latency.log` | Per-process CPU run time (CPU stress signal) |

All three log files contain `=== EXPERIMENT: <name> START/END ===` markers for per-experiment attribution.

---

## Results Files

```
results/
├── baseline.csv / delay.csv / loss.csv       — latency CSVs
├── bandwidth.csv / reordering.csv
├── cpu_stress.csv / chaos_combined.csv
├── bandwidth_throughput.csv                  — download speed samples
├── sched_latency.log                         — scheduler eBPF events
├── retransmissions.log / packet_drops.log    — network eBPF events
├── pod_metrics_*.csv                         — kubectl top pods per experiment
├── chaos_pod_metrics.csv
├── report_extended.html                      — interactive dashboard (self-contained)
├── diff_report.html                          — regression comparison
├── fault_matrix.md                           — cause→kernel→app table
├── latency_comparison_extended.png           — static chart (3 panels)
├── baseline_reference.json                   — stored reference for diff
└── pipeline_extended.log                     — full pipeline log
```

---

## Viewing Reports

**On headless VM (most common):**
```bash
# Find your VM's IP
ip addr show | grep 'inet ' | grep -v 127

# Serve results folder
python3 -m http.server 8080 --directory results/

# On Windows browser:
http://<VM_IP>:8080/report_extended.html
```

**The HTML report is self-contained** — if Chart.js was downloaded during report generation,
it's embedded inline and the page loads instantly with no network dependency.

**Copy to Windows:**
```bash
# From Windows PowerShell:
scp -r ubuntu@<VM_IP>:~/g_project/GRS-Project/results/ C:\Users\You\Desktop\
# Then open results\report_extended.html directly in browser
```

---

## Running Individual Experiments

```bash
# Any single experiment
sudo bash experiments/run_baseline.sh
sudo bash experiments/run_loss.sh
sudo bash experiments/run_chaos_combined.sh

# Generate reports from existing results
sudo bash generate_report_extended.sh
sudo bash generate_diff_report.sh
sudo bash generate_diff_report.sh --save-as-reference  # save current as baseline
python3 plot_results_extended.py
```

---

## Diff / Regression Detection

```bash
# After first pipeline run, save as reference:
bash generate_diff_report.sh --save-as-reference

# After a code/config change, run pipeline again then compare:
sudo ./run_full_pipeline_extended.sh
bash generate_diff_report.sh
# Opens diff_report.html — red ▲ = regression, green ▼ = improvement
```

---

## Fault Injection Scripts

| Script | Usage |
|---|---|
| `fault_injection/inject_fault.sh delay 200` | tc netem delay |
| `fault_injection/inject_fault.sh loss 20` | tc netem loss |
| `fault_injection/inject_fault.sh clear` | Remove all tc rules |
| `fault_injection/bandwidth.sh inject 1mbit` | tc tbf bandwidth cap |
| `fault_injection/reordering.sh inject 100 25` | tc netem reorder |
| `fault_injection/cpu_stress.sh start 4 60` | stress-ng |
| `fault_injection/chaos_combined.sh start 20 4 60` | loss + CPU stress |
