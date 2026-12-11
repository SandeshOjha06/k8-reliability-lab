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

