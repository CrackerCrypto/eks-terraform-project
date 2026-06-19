# Implementing Karpenter for Node Management

Notes on the current setup (from `modules/eks/`, `modules/vpc/`, and `environment/eks/terragrunt.hcl`):

- EKS module is `terraform-aws-modules/eks/aws` v21, with `compute_config.enabled = false` — must stay off, since EKS Auto Mode and Karpenter conflict.
- A `system` managed node group already exists with a `CriticalAddonsOnly` taint, and a `general` managed node group has static sizing — this is the same split Karpenter setups use (static group for core add-ons, Karpenter for everything else).
- `enable_irsa = true` and an OIDC provider already exist; the IRSA pattern is already used three times in `irsa.tf` (vpc-cni, ebs-csi, lbc) — Karpenter's controller role would follow the same pattern.
- The `eks-pod-identity-agent` addon is already installed, so Pod Identity is also an option instead of IRSA for the Karpenter controller.
- `helm` and `kubernetes` providers are already generated per-unit in `environment/eks/terragrunt.hcl` (the `generate "k8s_providers"` block), so Helm releases can go straight into the `eks` module.
- `enable_cluster_creator_admin_permissions = true` means the cluster uses the EKS **access entries** API, not the `aws-auth` ConfigMap — this affects how Karpenter's node role gets cluster auth.
- `modules/vpc` is now a real `terraform-aws-modules/vpc/aws` v6.6.0 module with public/private/database subnets, NAT/IGW, and `kubernetes.io/cluster/<cluster_name>` tags already wired — checked in and ready to consume.

## Steps

1. ~~**Finish the VPC module first.**~~ **Done.** `modules/vpc` provisions real public/private/database subnets via `terraform-aws-modules/vpc/aws`. It does **not** yet carry `karpenter.sh/discovery=<cluster_name>` tags — that's still needed and is covered in step 6 below, since Karpenter discovers subnets/security groups by that tag.

2. **Create a node IAM role + instance profile for Karpenter-launched nodes.** Separate from the managed-node-group role: needs `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly`, `AmazonSSMManagedInstanceCore`. The official `terraform-aws-modules/eks/aws//modules/karpenter` submodule creates this (plus the controller role and SQS/EventBridge wiring below) in one go — fits the module sourcing pattern already used in this repo.

3. **Create the Karpenter controller IAM role.** Either IRSA (same pattern as `vpc_cni_irsa`/`ebs_csi_irsa` in `irsa.tf`, using `module.eks.oidc_provider_arn`) or a Pod Identity association (the pod-identity addon is already enabled). The `karpenter` submodule from step 2 generates the matching IAM policy (EC2 fleet/launch-template/spot, `iam:PassRole` to the node role, `ssm:GetParameter` for AMI resolution, pricing API, etc.).

4. **Add an SQS queue + EventBridge rules for interruption handling.** Needed so Karpenter reacts to spot interruption / instance-rebalance / instance-terminating events. The same `karpenter` submodule provisions this automatically.

5. **Add an EKS access entry for the new node role.** Since the cluster is on the access-entries API, EC2 instances Karpenter launches need an `EC2_LINUX`/`EC2_ARM` type access entry tied to that node role, or they won't be able to join the cluster. This goes in the `module.eks` block's `access_entries` input alongside the existing config.

6. **Tag subnets and the cluster's node security group** with `karpenter.sh/discovery = <cluster_name>` (and any other selector tags planned) so `EC2NodeClass` can find them without hardcoded IDs.

7. **Deploy the Karpenter controller via Helm**, using the `helm` provider already generated for the `eks` unit. Pull `oci://public.ecr.aws/karpenter/karpenter`, set `settings.clusterName`/`clusterEndpoint`, wire the service account to the IRSA/pod-identity role from step 3, and pin a `nodeSelector`/toleration so the controller pod lands on the existing `system` node group (matches its `role=system` label and `CriticalAddonsOnly` taint).

8. **Define `EC2NodeClass` and `NodePool` custom resources.** `EC2NodeClass` ties to the AMI family (match the existing `AL2023_ARM_64_STANDARD`), the instance profile from step 2, and the discovery-tag selectors from step 6. `NodePool` defines instance requirements (arch, capacity type spot/on-demand), resource limits, and the disruption/consolidation policy. Apply these as Terraform-managed manifests (`kubectl_manifest`/`kubernetes_manifest`) so they're tracked in the same plan/apply cycle, or as a follow-on Helm values file.

9. **Wire Terragrunt dependencies.** Any new resources (node role, controller role, SQS, access entries) need the same `dependency "vpc"` style block already used in `environment/eks/terragrunt.hcl` for subnet/VPC IDs, plus references to `module.eks` outputs (cluster name, OIDC ARN, endpoint).

10. **Validate end-to-end**, then cut over: deploy a workload with no node-group affinity, confirm Karpenter provisions a node, confirm it registers (access entry working), confirm scheduling and scale-down/consolidation behave as expected — then shrink or remove the static `general` node group since Karpenter now owns that capacity.
