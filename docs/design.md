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