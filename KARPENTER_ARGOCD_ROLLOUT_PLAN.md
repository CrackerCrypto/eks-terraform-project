# Karpenter → ArgoCD Rollout Plan

This is the sequencing decision for how Karpenter and ArgoCD get rolled out, written down so it doesn't need re-deriving later. It sits on top of `KARPENTER_PLAN.md` and `ARGOCD_PLAN.md` — those two cover the mechanics of each piece individually; this doc covers the order they happen in and exactly how Karpenter's ownership hands off from Terraform to ArgoCD.

## The decision

Karpenter goes in **fully via Terraform first** (`helm_release` + `kubernetes_manifest` for the controller and its CRs), gets validated end-to-end on its own, and only then does ArgoCD get bootstrapped and take over Karpenter's ongoing config.

The alternative — bootstrapping ArgoCD first and putting Karpenter straight into GitOps — was rejected because it means debugging two unproven systems at once: if a node fails to provision, you can't tell whether the bug is in the Karpenter config itself or in ArgoCD's sync/Helm-rendering layer. Standing Karpenter up via Terraform first means a `terraform apply` failure is unambiguous — it's a Karpenter/IAM/tag problem, full stop. ArgoCD only enters the picture once Karpenter is already proven to work, so the migration step is "move a known-good config," not "debug two things simultaneously."

This means Karpenter's ownership crosses from Terraform to ArgoCD exactly once, in a deliberate step (Phase 4 below) — not never, and not from day one.

## Current state

Already done, ahead of this plan:
- `modules/vpc` is a real `terraform-aws-modules/vpc/aws` module; private subnets carry `karpenter.sh/discovery = <cluster_name>` (`modules/vpc/main.tf`).
- `modules/eks/main.tf:78-80` tags the cluster's shared node security group with the same `karpenter.sh/discovery` key via `node_security_group_tags`.
- `modules/eks/main.tf:85-97` already declares `module "karpenter"` (`terraform-aws-modules/eks/aws//modules/karpenter`), which provisions, with defaults left mostly as-is:
  - The node IAM role (`<cluster_name>-karpenter-node`, no instance profile — modern Karpenter v1+ references the role directly via `EC2NodeClass.spec.role`).
  - An EKS access entry for that node role (`create_access_entry` defaults to `true`).
  - A Pod Identity association for the controller (`create_pod_identity_association = true`, defaults to namespace `kube-system` / service account `karpenter`).
  - The SQS queue + EventBridge rules for spot/rebalance interruption handling (`enable_spot_termination` defaults to `true`).

Not yet done: the Helm release for the controller itself, the `EC2NodeClass`/`NodePool` manifests, any validation, and all of ArgoCD.

## Phase 1 — Karpenter controller + CRs via Terraform

1. **Add the Helm release.** New resource (e.g. `modules/eks/karpenter.tf`, same root module so the already-generated `helm`/`kubernetes` providers apply directly — no new Terragrunt wiring needed):
   - Chart `oci://public.ecr.aws/karpenter/karpenter`, version pinned explicitly (check Karpenter's EKS-version compatibility matrix at apply time).
   - `settings.clusterName = module.eks.cluster_name`
   - `settings.clusterEndpoint = module.eks.cluster_endpoint`
   - `settings.interruptionQueue = module.karpenter.queue_name`
   - `serviceAccount.name = "karpenter"`, deployed into `kube-system` — must match the Pod Identity association's defaults from `module.karpenter`.
   - `nodeSelector: { role: system }` plus a toleration for the `CriticalAddonsOnly:NoSchedule` taint, so the controller pod actually schedules onto the static `system` node group.
   - `depends_on = [module.eks, module.karpenter]`.

2. **Add `EC2NodeClass` and `NodePool`** as `kubernetes_manifest` resources, applied after the Helm release (`depends_on = [helm_release.karpenter]` — the CRDs ship with the chart):
   - `EC2NodeClass.spec.role = module.karpenter.node_iam_role_name`, `amiFamily = "AL2023"`.
   - `subnetSelectorTerms` and `securityGroupSelectorTerms` both keyed on `karpenter.sh/discovery = <cluster_name>`.
   - `NodePool` requirements: `kubernetes.io/arch in [arm64]` (matches the `system` group's `AL2023_ARM_64_STANDARD`), capacity-type `[spot, on-demand]`, a `limits` block as a cost ceiling, `disruption.consolidationPolicy = WhenEmptyOrUnderutilized`.

3. `terraform apply`.

## Phase 2 — Validate Karpenter actually works

Don't move on to ArgoCD until all of these are true:
- `kubectl get pods -n kube-system -l app.kubernetes.io/name=karpenter` shows the controller `Running` on a `system`-labeled node.
- Deploy a throwaway pod with no node-group affinity and resource requests that don't fit on the existing `system` nodes. Confirm:
  - `kubectl get nodeclaims` shows a new claim.
  - A new EC2 instance appears and joins the cluster as a `Ready` node — this proves the access entry (`create_access_entry`), the node IAM role, and the discovery tags (subnets + SG) are all correct.
- Delete the test workload and confirm the node is consolidated away (`disruption.consolidationPolicy` doing its job).
- Spot-check the interruption path is wired (queue exists, EventBridge rules target it) — doesn't need a live spot interruption to verify, just that `module.karpenter.queue_name`/`event_rules` exist and the controller's IAM policy includes `sqs:*` on that queue.

Only once this is solid does Phase 3 start — at that point Karpenter is a known-good, already-working piece of infra, and ArgoCD is the only new variable being introduced.

## Phase 3 — Bootstrap ArgoCD (one-time, Terraform-managed)

This is `ARGOCD_PLAN.md` steps 1-6, 8-9, done in this order:

1. Pick the GitOps source of truth (a `gitops/` directory in this repo, or a separate repo).
2. `helm_release` for `argo-cd` (from `argoproj.github.io/argo-helm`) into a new `argocd` namespace, same `nodeSelector role=system` + `CriticalAddonsOnly` toleration pattern as Karpenter's controller — Terraform-managed, one-time, not GitOps-managed itself.
3. IRSA/pod-identity role for `argocd-repo-server` if it needs to pull from a private OCI registry or read secrets — same pattern as `vpc_cni_irsa`/`ebs_csi_irsa`/`load_balancer_controller_irsa` in `irsa.tf`.
4. Git credentials as a `kubernetes_secret` (labeled `argocd.argoproj.io/secret-type: repository`), sourced from Secrets Manager/SSM via a data source, not a literal in state.
5. Deploy AWS Load Balancer Controller as a second one-time bootstrap release (IRSA role already exists at `load_balancer_controller_irsa` in `irsa.tf:33-46`) — needed before ArgoCD's UI is reachable via Ingress/ALB.
6. **App-of-apps**: a single `kubernetes_manifest` defining one ArgoCD `Application` pointed at the GitOps repo/path from step 1. This is the only ongoing "app" Terraform ever manages directly — everything else (Karpenter, eventually) gets discovered and synced by ArgoCD from git on its own, fanning out from this one root `Application`.
7. Sync policy: automated sync + self-heal + prune for infra-ish addons like Karpenter (recommended), manual approval for new app workloads until trust is established. Replace the default admin secret with real SSO/RBAC.

Validate: ArgoCD pods land on `system`, UI/CLI login works, the app-of-apps `Application` shows `Synced`/`Healthy`, a trivial git push is picked up automatically.

## Phase 4 — Migrate Karpenter from Terraform into ArgoCD

This is the handoff. Goal: zero node churn, zero controller downtime — the live Kubernetes objects don't get deleted and recreated, just re-pointed to a different owner.

1. **Write the GitOps equivalents first, before touching Terraform state.** Translate the Helm release's `set`/`values` blocks into a `values.yaml` (or inline `valuesObject`) for an ArgoCD `Application` of type Helm, targeting the same chart, same pinned version, same namespace, same release name. Do the same for the `EC2NodeClass`/`NodePool` YAML — these can usually be copied near-verbatim from the `kubernetes_manifest` resource bodies.
2. **Add this as a child `Application`** under the app-of-apps root from Phase 3, in the GitOps repo. Don't sync it yet if your ArgoCD project has auto-sync on — disable auto-sync for this one `Application` first, or land the manifests in a branch/path it doesn't watch yet.
3. **Remove Karpenter's resources from Terraform state without destroying them**: `terraform state rm` on the `helm_release.karpenter` and the `kubernetes_manifest` resources (NodePool, EC2NodeClass). This drops them from Terraform's bookkeeping but leaves the live objects in the cluster untouched.
4. **Point ArgoCD at them and sync.** Since the chart/version/namespace/release name match what's already running, ArgoCD's render-and-apply will patch the existing objects in place (same name/namespace/kind) rather than recreate them. Confirm `Synced`/`Healthy` with no pod restarts on the Karpenter controller.
5. **Clean up the orphaned Helm release secret** left behind by Terraform's `helm_release` provider (a `sh.helm.release.v1.karpenter.v1...` secret in `kube-system`) — it's inert once nothing manages it, safe to delete manually.
6. **Delete the now-empty resource blocks** from `modules/eks/karpenter.tf` (the HCL itself, now that state no longer tracks them) — keep `module.karpenter` (the IAM/SQS/access-entry submodule) untouched; that part stays in Terraform permanently.

Final division of responsibility after this phase:
- **Terraform**: VPC, EKS cluster, node groups, all IAM (including Karpenter's node role, controller role/pod-identity, SQS/EventBridge), access entries, the one-time ArgoCD + AWS LBC bootstrap releases, the single app-of-apps `Application`.
- **ArgoCD**: Karpenter's Helm release and `NodePool`/`EC2NodeClass` config, plus anything else added to the GitOps repo afterward — all continuously reconciled from git, no more `terraform apply` needed to change a `NodePool` limit or bump the Karpenter chart version.

## Open decisions still pending

- Exact Karpenter chart version to pin in Phase 1 (check compatibility with the EKS 1.35 control plane at apply time).
- GitOps repo location: folder in this repo vs. a separate repo (Phase 3, step 1) — affects what credentials get provisioned in step 4.
- Whether Karpenter's `Application` gets auto-sync + self-heal + prune from the moment it's added, or starts manual until the migration is confirmed stable.
