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

