# Implementing ArgoCD for GitOps Management

Goal: ArgoCD takes over ongoing reconciliation of Kubernetes objects and Helm releases from git. Terraform still has to bootstrap ArgoCD onto the cluster first, since something has to put it there before it can manage anything itself.

Division of responsibility after this is implemented:
- **Terraform** owns: cluster/IAM/network infra, plus the one-time bootstrap of ArgoCD (and AWS Load Balancer Controller).
- **ArgoCD** owns: continuous drift-correction/sync of everything deployed onto the cluster afterward (Karpenter, app workloads, etc.), driven from a git repo.

## Steps

1. **Decide the GitOps source of truth.** Pick where `Application`/`ApplicationSet` manifests and Helm values for Karpenter, AWS LBC, and workloads will live — a new directory in this repo (e.g. `gitops/`) or a separate repo. A separate repo is the cleaner long-term split (infra vs. workloads), but a folder here works fine to start. This choice determines what credentials ArgoCD needs in step 4.

2. **Bootstrap ArgoCD itself via the existing `helm` provider.** Add a `helm_release` for the `argo-cd` chart (from `https://argoproj.github.io/argo-helm`) inside `modules/eks`, into a new `argocd` namespace — the helm provider config is already generated for this unit in `environment/eks/terragrunt.hcl:13-41`, so no new provider wiring is needed. Pin the chart version, and schedule the pods onto the existing `system` node group using the same `nodeSelector role=system` + `CriticalAddonsOnly` toleration pattern as Karpenter's controller.

3. **Give ArgoCD AWS access if it needs it.** If the repo-server needs to pull charts from a private OCI registry (ECR) or read secrets from Secrets Manager/SSM, create an IRSA or pod-identity role for the `argocd-repo-server` (and/or `argocd-application-controller`) service account — same submodule pattern as `vpc_cni_irsa`/`ebs_csi_irsa`/`load_balancer_controller_irsa` in `irsa.tf`.

4. **Provision ArgoCD's git credentials as a Kubernetes Secret.** Use a `kubernetes_secret` resource (via the already-configured `kubernetes` provider) in the `argocd` namespace, labeled `argocd.argoproj.io/secret-type: repository`, sourcing the actual token/SSH key from AWS Secrets Manager/SSM via a data source rather than a literal value in state.

5. **Deploy the AWS Load Balancer Controller as a second bootstrap release**, before or alongside ArgoCD. Its IRSA role already exists (`load_balancer_controller_irsa` in `irsa.tf:33-46`) but nothing installs the chart yet — ArgoCD's UI/API will need an Ingress/ALB to be reachable, so LBC needs to exist first. Deploy it the same way as ArgoCD: a one-time `helm_release` owned by Terraform, not by GitOps.

6. **Create the root "app-of-apps" `Application`.** Once ArgoCD is running with repo access, add a single `kubernetes_manifest` defining one ArgoCD `Application` that points at the GitOps repo/path from step 1. This is the only ongoing "app" Terraform manages — everything else ArgoCD discovers and syncs from git on its own.

7. **Move ongoing ownership of addons out of Terraform.** Per the Karpenter plan's steps 7-8 (see `KARPENTER_PLAN.md`), the Karpenter Helm release and `NodePool`/`EC2NodeClass` manifests become entries in the GitOps repo instead of Terraform `helm_release`/`kubectl_manifest` resources. Terraform keeps the IAM roles, SQS queue, and access entries (anything ArgoCD has no permission to create); the chart installs and CRs move to git.

8. **Set sync policy and RBAC.** Decide automated sync + self-heal + prune (recommended for infra-ish addons like Karpenter/LBC config) vs. manual approval (recommended for new app workloads until trust is established). Replace the default ArgoCD admin secret with real SSO/RBAC so UI access isn't a single shared credential.

9. **Wire it into the existing Terragrunt unit.** Add the bootstrap `helm_release`/`kubernetes_secret`/`kubernetes_manifest` resources to `modules/eks` so they reuse the existing `dependency "vpc"` block and EKS module outputs in `environment/eks/terragrunt.hcl` — no new Terragrunt unit needed unless ArgoCD's lifecycle should be decoupled from the cluster's own state file.

10. **Validate end-to-end.** Confirm the ArgoCD pods land on `system`, log into the UI/CLI, confirm the app-of-apps `Application` shows `Synced`/`Healthy`, push a trivial change to the GitOps repo and confirm it's picked up automatically, then migrate Karpenter/LBC config per step 7 and confirm Terraform no longer manages their ongoing Helm state — only the bootstrap-level IAM and the two one-time releases remain in Terraform.
