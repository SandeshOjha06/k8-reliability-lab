# Design Doc: k8s-reliability-lab

## Section 1: Goal, non-goals, success criteria

### Goal

Build and operate a small two-service app on a 3-VM kubeadm cluster
(1 control plane, 2 workers) to practice running a system end to end:
deploy it, observe it, break it, and fix it. The findings (measurements
and postmortems) are the product; the app is only a vehicle.

### Non-goals

- A feature-rich app: the app stays trivial so the effort goes into the platform.
- A real cloud deployment: no cloud account, so everything runs on local VMs.
- Multi-cluster: out of scope for six weeks.
- A service mesh: adds complexity without helping the reliability goals.
- Control-plane high availability: a single control plane is enough for a lab.

### Success criteria

1. Running one script rebuilds the cluster from scratch.
2. Pushing a commit to main builds, tests, pushes an image and updates
   the running service, with no manual step in between.
3. One dashboard and one SLO-based alert exist, and the alert has been
   triggered on purpose.
4. At least 4 failures are injected, each with a written postmortem.
5. A runbook lets someone else diagnose the most common failure without me.

### Decision log

- Chose: 3 VMs (1 control plane + 2 workers).
- Considered: 2 nodes (1 control plane + 1 worker).
- Cost: about 7 GB of RAM instead of about 6 GB, so a tighter memory budget.
- Why: with one worker, a node failure takes everything down, so the most
  convincing experiment (drain a worker and watch pods reschedule) is impossible.

## Section 2: Constraints

| Constraint | Fact | Consequence |
|---|---|---|
| CPU | 20 threads | Not a limit. 2 vCPUs per VM. |
| RAM | 15 GiB total, no swap. About 10 GiB available with both local clusters stopped (measured just after a reboot, so likely optimistic) | VMs get about 7 GB in total, leaving about 3 GB for the desktop. With no swap, running out of memory means the kernel kills a process, possibly a whole VM. |
| Disk | 47 GB free on `/`. Old VMs use about 9 GB. Docker holds about 20 GB, of which about 10 GB is reclaimable build cache | 10 GB disk ceiling per new VM (worst case 30 GB). The disk check passed with a 5 GB reserve. |
| Single host | All nodes share one laptop | Faults are simulated (tc netem, drains, limits). Real hardware failure and real network latency are not tested. State this limit in the write-up. |
| Other clusters | Host kubeadm cluster: kubelet disabled. Kind cluster (ovs-cni): restart policy set to `no` | Re-enable only deliberately. Use a separate kubeconfig file for this lab. |
| Working rule | Browsers closed, or minimal, during lab sessions | Browsers were the largest memory users measured. |

### VM sizing (estimates, to be measured in week one)

- Control plane: 2 vCPU, 2 GB RAM.
- Each worker: 2 vCPU, 2.5 GB RAM.
- 10 GB disk ceiling per VM.
- Fallback if memory is too tight: 1 control plane + 1 worker (2 GB + 4 GB).

### Open items

- Re-measure memory with all three VMs running (week one). The 11 GiB figure
  is without the VMs, so the real margin is unknown until then.
- The next real reboot is the final test that neither old cluster comes back.
  The daemon-restart test passed, but it is not identical to a reboot.
- Check whether Multipass VMs have swap (believed not, unverified).

### Decision log

- Chose: about 7 GB of RAM for the three VMs.
- Considered: 6 GB (2 GB control plane + 4 GB for a single worker).
- Cost: about 3 GB left for the desktop, so lab sessions run with browsers closed.
- Why: the extra worker is what makes a node-failure experiment possible.



## Section 3: App and architecture

### Architecture

```text
load script --> api (Go, 2 replicas) --> backend (Go, 2 replicas) --> redis (1 replica, PVC)
                   |                          |
                   +-- /metrics --------------+--> Prometheus --> Grafana
```

### Components

- **api:** takes HTTP requests, calls `backend` and returns the result.
  It must return a 5xx when `backend` fails. Exposes request count, latency
  and errors at `/metrics`.
- **backend:** increments a counter in Redis. Has a deliberate slow-mode
  switch to create latency on demand, and an endpoint that allocates memory
  for fault 5.
- **redis:** one replica with a PVC (a request for disk that survives
  rescheduling). It is the stateful piece that keeps failures realistic.

### Cluster rules

- **Spread:** a rule so the replicas of each service land on different
  workers. Without it, a node-failure test can prove nothing.
- **Kubeconfig:** a separate file for this cluster, selected explicitly,
  so no command can hit another cluster by accident.

### Platform choices

- Ubuntu 24.04 LTS for the VMs.
- containerd as the container runtime.
- Flannel as the network add-on.
- Kustomize for manifests.
- Kubernetes version: the current supported release on kubernetes.io,
  chosen at build time.

### Decision log

- Chose: Flannel.
- Considered: Calico.
- Cost: Flannel does not enforce NetworkPolicy (to verify), so a
  NetworkPolicy experiment would need Calico later.
- Why: simpler and lighter on memory, which is the tightest constraint.

load script --> api (Go, 2 replicas) --> backend (Go, 2 replicas) --> redis
(1 replica, PVC)
| |
+-- /metrics --------------+--> Prometheus --> Grafana


api: takes HTTP requests, calls backend, returns a result. It must return 5xx when backend fails. Exposes request count, latency and errors at /metrics.

backend: increments a counter in Redis. Has a deliberate slow mode switch to create latency on demand, and an endpoint that alocates memory for fault.

redis: one replica with a PVC (a request for disk that survives rescheduling). It is the
stateful piece that keeps failures realistic.

Spread: a rule so replicas of each service land on different workers. Without it a nodefailure test can prove nothing

Kubeconfig: a separate file for this cluster, selected explicitly, so no command can hit another cluster by accident

## Section 4: Delivery model

### Decision

GitOps with Argo CD.
Fallback: a self-hosted GitHub runner on one worker.

### Why

In a pull-based model, the CI pipeline holds no cluster credential. Argo CD,
running inside the cluster, pulls the desired state from the deploy repo.
For a public repo it needs no credential; for a private one it uses a
read-only token.

- **Credentials are moved and weakened, not eliminated.** The cluster needs
  only read access to the deploy repo. CI needs write access to that one
  repo and nothing else, so the deploy-repo token is the secret to protect.
- **Outbound-only networking.** The cluster initiates every connection, so it
  needs no inbound exposure. GitHub's runners cannot reach VMs on a laptop,
  but the VMs can reach GitHub.

### Alternatives considered

- **Self-hosted runner:** simpler and lighter on memory, but a runner that
  executes repo code sits next to the cluster and holds a cluster credential.

### Flow

```text
push to app repo
  --> GitHub Actions: test, build image, push to GHCR (tag = git SHA)
  --> Actions commits the new tag to the deploy repo (kustomize edit set image)
  --> Argo CD in the cluster notices the change and applies it
```

- Two repos: the app repo (code and CI) and a small deploy repo (Kustomize
  manifests). Separate repos stop CI's own commit from triggering CI again.
- Public GHCR images need no pull secret; private ones do.

### Known limitation

Argo CD polls the repo about every three minutes by default (to verify), so a
deploy is not instant. Trigger a manual sync when impatient.

### Week-one spike

Install Argo CD in its minimal form (verify what the core install includes)
once the cluster is up, with Prometheus, Grafana and the app running.
Sample `available` memory on each worker every few seconds for 60 minutes or
more, including at least one forced Argo CD sync and one load run.

- **Pass:** the lowest `available` stays at or above 500 MB on both workers,
  and there are zero OOM kills in the kernel log, and zero pod evictions
  in cluster events.
- **Fail:** any of those three fails. OOM kills and evictions fail the spike
  whatever the number says. Switch to the self-hosted runner and record the
  measurements as the reason.
- Record the real minimum even on a pass. The 500 MB threshold is
  **provisional**: a judgment about headroom, not a measured value.

### Risks

| Risk | Likelihood | Impact | How we would notice | Mitigation |
|---|---|---|---|---|
| Worker memory too tight for Argo CD + Prometheus + app | Medium | High | Spike rule fails | Fall back to a self-hosted runner |
| Host runs out of memory, kernel kills a VM | Medium | High | A VM vanishes; low `available` in `free -h` | Browsers closed during lab sessions |
| Argo CD self-heal reverts injected faults | High, if enabled | Medium | A fault disappears within minutes | Inject via Git, or disable self-heal per experiment |
| Deploy-repo token expires | Medium | Low | CI succeeds, cluster never updates | Calendar reminder; set expiry deliberately |
| GHCR or internet down during an experiment | Low | Medium | `ImagePullBackOff` | Pre-pull images; use a public repo |
| Argo CD learning eats time | Medium | Medium | Behind the milestone schedule | Cut order in section 7 |

Likelihood and impact ratings are judgments, not measurements.

### Decision log

- Chose: GitOps with Argo CD.
- Considered: a self-hosted runner.
- Cost: more memory and one more component to learn and debug.
- Why: CI holds no cluster credential, and the cluster only needs outbound access.
### Decision: Gitops with ArgoCD. Fallback: a self hoted Github runner on one worker
In a pull-based deployment model, the continuous integration (CI) pipeline does not store or use cluster credentials. Instead, the cluster pulls configuration updates directly from the deployment repository using a read-only token (or unauthenticated access if the repository is public).

This architecture provides two primary advantages:

    Reduced credential exposure: Secrets are shifted and scoped to lower privilege levels rather than eliminated. The cluster only requires read access to the repository, while the CI pipeline only requires write access scoped specifically to that single deployment repository.

    Outbound-only network access: The cluster initiates all connections outbound to fetch updates and requires no inbound network exposure. This allows external CI runners (such as GitHub Actions) to trigger deployments without needing direct network reachability to local or private virtual machines.


## Section 5: Observability

### Definitions

- **SLI (service level indicator):** a quantitative measurement of service
  behavior from the user's perspective, such as the fraction of requests that
  do not return a 5xx, or the fraction that finish under a latency threshold.
- **SLO (service level objective):** the target an SLI must meet over a
  compliance window, for example at least 99% availability over 30 days.
- **Error budget:** the unreliability the SLO allows, 100% minus the SLO.
  A 99% SLO gives a 1% error budget over the window.
- **Burn rate:** the observed error rate divided by the error rate the SLO
  allows: burn rate = observed error rate / (1 - SLO). A burn rate of 1
  spends the whole budget exactly at the end of the window. Higher values
  spend it proportionally faster.

### Why alert on burn rate

Burn-rate alerting ties paging to the reliability promise and to time, not to
a context-free failure percentage. A static error-rate threshold treats ten
seconds of 5% errors the same as ten hours of it, so it either pages on harmless
blips or misses a slow budget drain. Measuring how fast the budget is being
spent, across a paired long and short window, fires only when an ongoing
failure genuinely threatens the SLO within a bounded time.

### Indicators and objectives

| Item | Decision |
|---|---|
| SLI 1 (availability) | Fraction of `api` requests that do not return a 5xx. 4xx responses are client errors and do not count against the budget. |
| SLI 2 (latency) | Fraction of `api` requests that finish in under 300 ms |
| SLO 1 | 99% availability, provisional until the baseline run |
| SLO 2 | 95% of requests under 300 ms. Measured and graphed, no alert |

### The alert

- One fast burn-rate alert on availability. It fires when the burn rate is
  above the threshold in both a long and a short window.
- Threshold: about 14.4 (from memory of the SRE Workbook, to verify).
- Window: 30 minutes in the lab, so alerts fire in minutes. Real services use
  days. This is a deliberate trade-off to state in the write-up.

### Baseline first

Run the load script for an hour with no faults. Record the success ratio and
p95 latency, then set the SLOs below what the baseline achieves.

### Dashboard

Request rate, error ratio, latency percentiles, pod restarts per service,
node memory.

### Components

Prometheus, Grafana, kube-state-metrics, node-exporter, with short retention
(about two days). Left out: a logging stack, tracing, Alertmanager (at first).

### Illustrative arithmetic (not measurements)

At 10 requests per second over a 30-minute window there are 18,000 requests,
and a 99% SLO allows 180 failures.

- Everything fails: burn rate about 100, budget gone in about 18 seconds.
- 5% of requests fail: burn rate 5. A fast-burn alert at about 14.4 would not
  fire. That blind spot is the expected finding for fault 6.

### Decision log

- Chose: alert on availability burn rate only.
- Considered: alerting on latency too, and on pod restarts.
- Cost: slow degradation and single-replica crash loops do not page anyone.
- Why: one alert keeps memory and tuning time down. The restart panel on the
  dashboard covers the gap, and a second alert is a cut-line item.
## Section 6: Failure scenarios

Write a hypothesis before each run: what you expect and where you will see it
(which graph or command). Compare it with what happened in the postmortem.

### Must-do

| # | Fault | How to inject | Prediction (written before running) |
|---|---|---|---|
| 2 | Lose a worker abruptly | Stop that VM | Pods reschedule after roughly five minutes (to verify), but the Service stops routing to dead pods sooner |
| 3 | Wrong Service selector | Edit the selector | Pods stay Running and Ready, the Service has zero endpoints, nearly all requests fail, burn rate about 100, alert fires within the short window |
| 5a | Memory limit hit, rarely used endpoint | Low limit on `backend` plus the memory-allocating endpoint | One replica is OOMKilled and crash-loops, the other serves, a few requests fail, the SLO barely moves, the alert stays silent; the restart panel shows it |
| 5b | Memory limit hit, endpoint hit by every request | Same, with load on that endpoint | Both replicas crash-loop, nearly all requests fail, burn rate far past the threshold, the alert fires within the short window |
| 6 | Packet loss and delay between nodes | `tc netem` inside a worker VM | p95 rises and a small share of requests fail; the fast-burn alert does not fire |

### Stretch

- **1:** kill one `backend` pod.
- **4:** DNS down, by scaling CoreDNS to zero. Flannel does not enforce
  NetworkPolicy (to verify), so a NetworkPolicy experiment would need Calico.
- **7:** bad deploy via GitOps, using an image tag that does not exist. The old
  pods keep serving and Argo CD shows the app unhealthy.

### Key concepts

- **Fault 3:** a Service finds pods through its `spec.selector`, which must
  match the pods' `metadata.labels` (key and value). The selector may be a
  subset of the pod's labels. A Deployment has its own separate selector.
  With a mismatch the pods look healthy and the failure appears only in the
  error ratio. Check with `kubectl get endpoints backend`.
- **Fault 5:** a request is what the scheduler reserves, a limit is the
  ceiling, and a container over its limit is killed (`OOMKilled`, shown under
  Last State in `kubectl describe pod`). Repeated crashes give
  `CrashLoopBackOff` with growing delays. The SLO measures user impact, not
  cause, so the same OOM kill gives opposite alert results depending on how
  many replicas it takes out.

### Postmortem template (one page per fault)

1. Hypothesis (written before running)
2. What actually happened
3. How I detected it
4. How I diagnosed it, step by step
5. Root cause
6. What I would change (alert, config or runbook entry)

### Decision log

- Chose: faults 2, 3, 5a, 5b and 6 as must-do.
- Considered: pod kill, DNS failure and bad deploy as must-do.
- Cost: no DNS or GitOps-failure findings unless time allows.
- Why: the chosen five cover node failure, a Service bug, a resource limit and
  the network, which fits the cloud-networking direction.

## Section 7: Milestones and cut line

| # | Milestone | Done when | Estimate |
|---|---|---|---|
| M1 | 3-VM cluster, scripted | The script rebuilds it from scratch; 3 nodes Ready; memory and disk checked inside the VMs | Week 1 |
| M2 | App and manifests | `api` to `backend` to `redis` works across nodes; replicas spread; `api` returns 5xx when `backend` fails | Weeks 1-2 |
| M3 | CI/CD with GitOps | A push builds, tests, pushes to GHCR and updates the deploy repo; Argo CD applies it; spike result recorded | Weeks 2-3 |
| M4 | Observability and baseline | Dashboard, SLO and alert exist; one-hour baseline recorded; SLO set from it | Weeks 3-4 |
| M5 | Failures and runbook | Faults 2, 3, 5a, 5b and 6 run with postmortems; runbook for the most common failure | Weeks 4-5 |
| M6 | Write-up | README, architecture diagram, dev.to post | Week 6 |
| Side item | Terraform mini-item | `apply` and `destroy` work against LocalStack; README maps it to what was built by hand and states LocalStack's limits | About 2 days |

Week numbers are estimates, probably optimistic for a first Kubernetes build.

### Cut order if behind

1. Dashboard polish
2. Stretch faults 1, 4 and 7
3. A second alert (restarts)
4. Terraform mini-item

### Never cut

The design doc, the CI/CD pipeline, the postmortems, the write-up.

### Checkpoint

End of week 3. If M3 is not finished, cut from the list above before starting M4.

### Terraform mini-item scope

A VPC with two subnets, a security group and an S3 bucket with a simple policy,
run against LocalStack and not while the cluster is up (memory). Check
LocalStack's current free-tier and sign-up terms first. If it needs a card, the
item becomes local-resources-only, which is weaker.

### Decision log

- Chose: a fixed six-week scope with an explicit cut order.
- Considered: a looser plan with no cut line.
- Cost: some interesting extras are cut early.
- Why: findings need time to write up, and the cut line protects that time.


### Verified

- `lab-cp` (Ubuntu 24.04, 2 GB) has no swap (checked with `free -h` inside the VM).
- Idle baseline of one such VM: about 325 MiB memory used, 1.9 GiB disk used
  (before any Kubernetes components are installed).

## 8. M1 results (cluster)

### What was built
- Three Multipass VMs on Ubuntu 24.04: `lab-cp` (control plane), `lab-w1`, `lab-w2`.
- Kubernetes v1.37.4, containerd 2.3.8, runc 1.6.0, Flannel v0.28.11.
- `cluster/up.sh` builds everything. `cluster/down.sh` destroys it and removes the lab kubeconfig.

### Rebuild test (destroy, rebuild, smoke test)
| Stage | Time |
|---|---|
| VM launch (image cached) | about 4m37s |
| Node prep: lab-cp / lab-w1 / lab-w2 | 4m44s / 5m23s / 1m15s |
| kubeadm init | 1m32s |
| Flannel, worker join, nodes Ready | about 1m05s |
| **Total, warm image cache** | **18m39s** |

- All three nodes `Ready`. Cross-node pod ping: 3 of 3 packets, 0% loss.
- No StorageClass exists. Redis storage therefore needs its own PV (see section 3).
- No bootstrap tokens remain after the build.
- **Cold-cache time is not a single number.** It adds the Ubuntu image download, which I saw take anywhere from a few minutes to 17 minutes, depending on the network.

### Problems found and fixed
1. **Worker join failed.** Previously, `up.sh` wrote the `kubeadm` join command to a temporary file under the host's `/tmp` and tried to pass it to each worker with `multipass transfer`. Because Multipass runs as a confined snap, it cannot read files from the host's `/tmp`, so the transfer failed before the worker could join. Fix: the join command is piped from the control plane straight into each worker over stdin. No token file is written.
2. **"Hash mismatch" on image launch.** Multipass reported a SHA-256 mismatch on `ubuntu-24.04-server-cloudimg-amd64.img` (expected `ce8aacfc...`, got `5299fca8...`). Independent checks against `cloud-images.ubuntu.com` confirmed the upstream `SHA256SUMS` and stream metadata both matched `ce8aacfc...`. The `multipassd` logs showed `Qt error OperationCanceledError` interrupting the download after 2m13s, after which Multipass fell back to the cache and hashed the partial file (the same pattern happened earlier with `HostNotFoundError` hashing a 0-byte file). Once a download completed uninterrupted, hash verification passed and the image was cached. No code change was needed.
3. **A DNS failure killed node prep.** `prep-node.sh` aborted on `lab-cp` with `curl: (6) Could not resolve host: prod-cdn.packages.k8s.io` while fetching the Kubernetes apt key, causing `gpg: no valid OpenPGP data found`. Immediately afterward, lookups succeeded 5/5 on `lab-cp`, `lab-w1`, and the host, showing the failure was intermittent. `prep-node.sh` already retried `apt-get` calls, so retrying `curl` handles transient DNS/network blips instead of failing a multi-minute rebuild. Fix: added `curl --retry 10 --retry-delay 5 --retry-all-errors` to the five downloads in `prep-node.sh`.

### Not verified
- Whether any of the new curl retries has fired yet.
- Where the DNS failure came from: the host uplink, Multipass's DNS forwarder, or the VM's resolver.
- The control plane IP **changes on every rebuild** (10.178.1.213 at M1, 10.178.1.217 after this rebuild). Etcd embeds this IP, so any IP change needs a rebuild.
- Memory and disk numbers carried over from M1 (control plane 831 MiB used, workers about 450 MiB used, about 2.9 GiB host memory free with all VMs running) have not been re-measured on this rebuild.

## 9. M2: application design

### 9.1 Components and API

Request path: `loadgen → api → backend → redis`. Each hop goes through a Kubernetes Service. api and backend run two replicas each, spread across the workers. Redis runs one replica.

**Validation (shared, `internal/validate`).** An item id is 1–64 characters, each a letter, digit, underscore or hyphen. api checks it before building the backend URL, and backend checks it again. Checking in `api` rejects bad input at the edge before spending a network hop or interpolating untrusted characters into the backend URL path. Checking again in `backend` is defence in depth: `backend` can be reached directly via `kubectl port-forward` (or by tests/other callers) and owns the Redis key namespace.

**api** (:8080)
| Endpoint | Behaviour |
|---|---|
| `GET /api/items/{id}` | Validates id, calls backend `GET /items/{id}`, passes the result through |
| `PUT /api/items/{id}` | Validates id, forwards the body to backend `PUT /items/{id}` |
| `/healthz`, `/readyz`, `/metrics` | Probes and scrape; not counted in the SLI |

**backend** (:8081)
| Endpoint | Behaviour |
|---|---|
| `GET /items/{id}` | Reads `item:<id>` from Redis; 200 `{"id","value"}` |
| `PUT /items/{id}` | Body `{"value": string}`, max 1 KiB, unknown fields and trailing data rejected; writes Redis; 200 `{"id","value"}` |
| `POST /admin/slow?delay=…`, `DELETE /admin/slow` | Adds latency to every `/items` request on this replica; held in memory |
| `POST /admin/alloc?mb=N`, `POST /admin/free` | Holds memory, touching every page; total held is capped at 256 MiB (400 beyond the cap) |
| `/healthz`, `/readyz`, `/metrics` | Probes and scrape |

Admin endpoints are reachable only through `kubectl port-forward`. They have no authentication, which is a stated non-goal.

**loadgen** sends requests to api at a fixed rate (20 per second to start), whatever the responses are (open loop), with a 2 s client timeout. At 20 requests per second that bounds in-flight requests to about 40. The timeout exceeds api's 1 s backend timeout so that api's 504 can be observed. loadgen writes an id before it reads it, so a 404 is not mistaken for a failure.

**Errors**
| Condition | backend | api | loadgen records |
|---|---|---|---|
| Normal | 200 | 200 | ok |
| Unknown id | 404 | 404 | http_4xx |
| Bad id, bad body, oversized body | 400 | 400 | http_4xx |
| Redis error or slower than 500 ms | 503 | 502 | http_5xx |
| backend unreachable or no endpoints | n/a | 502 | http_5xx |
| backend slower than api's 1 s timeout | n/a | 504 | http_5xx |
| api's Service has no pods (fault 3) | n/a | n/a, never reached | conn_error |

Cancelled requests are treated like timeouts and return 503 in backend. If a caller cancels before `backend` finishes talking to Redis, the request was not served, so `503` keeps error handling to one simple failure path instead of inventing extra non-standard codes (and when a client truly disconnects, it never reads the response anyway).

A handler panic before any write makes net/http close the connection with no response. The server-side counter records 500 and a client sees a connection error. Verified by test? Partially: `TestInstrumentPanicRecords500AndRepanics` verifies the `500` counter and re-panic via `httptest.NewRecorder()`; the closed TCP connection from `net/http.Server` has not been tested over a live socket.

### 9.2 Metrics exposed

| Metric | Type | Labels |
|---|---|---|
| `http_requests_total` | counter | `service`, `route`, `method`, `code` |
| `http_request_duration_seconds` | histogram | `service`, `route` |
| `backend_injected_delay_seconds` | gauge | none |
| `backend_allocated_bytes` | gauge | none |
| `loadgen_requests_total` | counter | `result`: ok, http_5xx, http_4xx, conn_error, timeout |
| `loadgen_request_duration_seconds` | histogram | none |

- `route` is the route pattern, never the raw path, to keep label values bounded.
- Histogram buckets include `0.3` (`.005 .01 .025 .05 .1 .2 .3 .5 1 2.5`), because SLI 2 is "fraction under 300 ms".
- Probes and `/metrics` are not instrumented. Neither are `/admin/*`.
- Go runtime and process metrics come from the client library's default collectors.
- Each service builds its own `obs.Metrics` instance (no package-level global).

**Two views of one system.** api-side metrics count only requests that reach api. loadgen counts what a user experiences. **Fault 3** (wrong selector on api's Service): api's counters stop moving, the availability ratio has no data, and the burn-rate alert on api-side metrics cannot fire, while loadgen's `conn_error` rate rises. Keeping the SLI alert on `api`-side metrics for the experiment reproduces a real production blind spot (`0/0` evaluates to `NaN`, not `100%`), so the postmortem can demonstrate the silent alert and propose alerting on `loadgen`'s outside-in view as the fix. See section 5 for the Prometheus side (scrape, retention, alert rules).

### 9.3 Kubernetes layout

```text
deploy repo
  base/  api/ backend/ redis/ loadgen/   (Deployment + Service each; redis also StorageClass, PV, PVC)
  overlays/lab/  kustomization.yaml       (image tags, replica counts)
```
- One namespace, `lab`.
- **Probes** are process-only for both services. Keeping probes process-only prevents a slow or failing dependency from pulling all pods out of Endpoints and hiding `5xx` errors behind an empty Service; the cost is that a pod stays in rotation even when it cannot serve traffic cleanly.
- **Rollouts:** `maxUnavailable: 0`, `maxSurge: 1`.
- **Shutdown:** SIGTERM triggers `http.Server.Shutdown`, draining in-flight requests. The window where Kubernetes still routes new connections to a terminating pod is not covered by that. Whether a `preStop` sleep is needed is decided after exit check 5.
- **Resources (starting values, to be tuned by measurement):** api and backend 20m CPU / 32 Mi requests, 128 Mi memory limit; redis 50m / 64 Mi, 128 Mi limit; loadgen 10m / 16 Mi, 64 Mi limit. No CPU limits, because throttling would blur latency findings.
- **Spread:** api and backend use `topologySpreadConstraints` over hostnames, `maxSkew: 1`. What replacement pods do after a worker dies is a hypothesis for fault 2a.
- **Redis storage.** The cluster has no StorageClass (confirmed after the rebuild). Redis uses a static `local` PV on lab-w1 with node affinity, a StorageClass with no provisioner, and a Recreate rollout strategy. `up.sh` creates the directory on lab-w1 only, so `prep-node.sh` stays identical on every node. The path appears in both `up.sh` and the PV manifest. A static `local` PV gives Redis persistent storage across pod restarts without running a heavy storage controller (like Longhorn or Rook) on tight 2.5 GiB worker VMs.
- **Placement:** loadgen is pinned to lab-w1 so it keeps measuring when lab-w2 is killed in fault 2a.
- **Known limitation, untested:** losing lab-w1 takes out the data tier. Fault 2b is not run.

### 9.4 Images and registry
- App repo `k8s-reliability-lab-app`: `cmd/api`, `cmd/backend`, `cmd/loadgen`, `internal/{obs,validate,backend,…}`, one Dockerfile.
- Go 1.26 (`go.mod`). Pulling `github.com/prometheus/client_golang@v1.25.0` required Go >= 1.26.0 and switched the toolchain to `go1.26.12`; accepting it keeps current dependencies without pinning an older client library. The builder image must be Go 1.26, and CI must use Go 1.26.
- Dependencies: standard library mux, `go-redis` v9, the Prometheus client library.
- Images `ghcr.io/sandeshojha06/lab-api`, `lab-backend`, `lab-loadgen`. Tag `sha-<7 chars of commit>`, never `latest`. Packages are set to public after the first push, so the cluster needs no pull secret and no long-lived registry credentials sit in the lab VMs.
- The first push is manual, before CI exists.

### 9.5 Decisions
| ID | Decision | Date | Reasoning |
|---|---|---|---|
| A | Probes check the process only | 2026-12-22 | Keeps dependency failures visible as `5xx` rather than emptying Service endpoints. |
| B | In-cluster open-loop loadgen | 2026-12-22 | Sends fixed-rate traffic regardless of latency/errors and captures the outside-in view from inside the cluster. |
| C | Static local PV for Redis | 2026-12-22 | Cluster has no StorageClass; avoids running a heavyweight dynamic provisioner on 2.5 GiB workers. |
| D | Public GHCR packages | 2026-12-22 | Removes pull secrets from the lab cluster for non-sensitive learning images. |
| E | Repos: hub, `-app`, `-deploy` | 2026-12-22 | Separates docs/cluster bootstrap, app code/CI, and Kustomize manifests so CI commits don't re-trigger CI. |
| F | Fault 3 breaks api's Service | 2026-12-22 | Demonstrates the `0/0 → NaN` silent-alert blind spot when server-side metrics receive no traffic. |
| G | Go 1.26 accepted | 2026-12-24 | Required by `prometheus/client_golang@v1.25.0`; easier than pinning an older dependency. |

### 9.6 M2 exit checks (each needs pasted output)
1. `kubectl get pods -o wide -n lab`: api and backend each have two pods on different workers; redis and loadgen are on lab-w1; all Ready.
2. GET and PUT through `kubectl port-forward` return the expected codes.
3. `/admin/slow` and `/admin/alloc` change behaviour, and `/metrics` shows the matching series.
4. Stopping redis makes api return 502, not hang.
5. Deleting one backend pod causes no long run of 5xx. Hypothesis: in-flight requests drain cleanly via `http.Server.Shutdown`, but a few new requests may fail during the brief race between `SIGTERM` and EndpointSlice propagation; if so, add a `preStop` sleep.

### 9.7 Not verified
- That `preStop` sleep handling is available in Kubernetes 1.37.4.
- Whether a Service with no endpoints refuses connections (the fault 3 prediction).
- The 256 MiB total cap and `mb=200` actually triggering an OOM kill under the 128 Mi limit.

