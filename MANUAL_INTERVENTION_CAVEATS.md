# Manual Intervention Caveats — EKS Apply/Destroy

Issues hit while bootstrapping ArgoCD + the AWS Load Balancer Controller onto
this cluster, and while tearing it back down. Some are fixed permanently in
code; others are inherent AWS/Helm behaviors you'll hit again on future
fresh applies/destroys and have to handle by hand.

## 1. ALB controller webhook blocks unrelated Service creates (apply)

**Symptom:**
```
Internal error occurred: failed calling webhook "mservice.elbv2.k8s.aws":
failed to call webhook: Post "https://aws-load-balancer-webhook-service.kube-system.svc:443/...":
no endpoints available for service "aws-load-balancer-webhook-service"
```
Seen blocking CoreDNS addon creation, and separately blocking Karpenter's helm release.

**Root cause:** the LBC's `MutatingWebhookConfiguration` is registered by Helm
as soon as the chart installs, but it intercepts *all* `Service` create/update
operations cluster-wide. If the controller pod isn't `Ready` yet (still
starting), the webhook has zero endpoints and the API server rejects the
operation outright (`failurePolicy: Fail`). Any resource racing the
controller's startup — CoreDNS, Karpenter's service, etc. — can get caught.

**Fix (code):** added `depends_on = [module.eks]` to `helm_release.alb_controller`,
and `depends_on = [..., helm_release.alb_controller]` to `helm_release.argocd`
and `helm_release.karpenter`, so nothing that creates a `Service` runs until
the controller is up.

**If it still happens:** confirm the controller pod is `Running`/`Ready`
(`kubectl get pods -n kube-system -l app.kubernetes.io/name=aws-load-balancer-controller`),
then just re-run apply.

## 2. ALB controller pod FailedScheduling

**Symptom:**
```
0/2 nodes are available: 2 node(s) had untolerated taint(s).
```

**Root cause:** the `system` managed node group carries the
`CriticalAddonsOnly=true:NoSchedule` taint. The ALB controller's helm release
had no `nodeSelector`/`tolerations`, so it couldn't schedule anywhere.

**Fix (code):** added to `helm_release.alb_controller` in `modules/eks/argocd.tf`:
```hcl
set { name = "nodeSelector.role" ; value = "system" }
set { name = "tolerations[0].key" ; value = "CriticalAddonsOnly" }
set { name = "tolerations[0].value" ; value = "true" ; type = "string" }
set { name = "tolerations[0].effect" ; value = "NoSchedule" }
```

## 3. Helm `set` block type coercion turns "true" into a boolean

**Symptom:**
```
Deployment in version "v1" cannot be handled as a Deployment:
json: cannot unmarshal bool into Go struct field Toleration.spec.template.spec.tolerations.value of type string
```

**Root cause:** Helm's `set`/`--set` does YAML-style type inference —
`value = "true"` gets rendered as the boolean `true`, not the string `"true"`.
Kubernetes' `Toleration.value` field is strictly a string, so the manifest
fails API validation. (Values passed via a YAML heredoc `values` block don't
have this problem, since `value: "true"` is unambiguously quoted there.)

**Fix (code):** add `type = "string"` to that specific `set` block to force
`--set-string` semantics instead of type inference.

## 4. Orphaned Helm release after an interrupted apply

**Symptom:**
```
Error: cannot re-use a name that is still in use
```
on a `helm_release` resource that Terraform's plan shows as `+ create`
(i.e. state has no record of it).

**Root cause:** if `terraform apply` is killed (Ctrl+C) after Helm has
already installed the release but before Terraform persists that to state,
you end up with a real release in the cluster that Terraform doesn't know
about. The next apply tries `helm install` again and Helm rejects the
duplicate name.

**Manual fix:** clear the orphaned release before re-applying:
```
helm uninstall <release-name> -n <namespace>
```

## 5. ALB-backed Ingress hangs on destroy, eventually times out

**Symptom:**
```
helm_release.argocd: Still destroying... [id=argocd, 03m+ elapsed]
...
Error: uninstallation completed with 1 error(s): context deadline exceeded
```

**Root cause:** the ArgoCD chart's AWS ingress mode creates an `Ingress` with
a finalizer (`ingress.k8s.aws/resources`) held by the ALB controller. Deleting
the Ingress doesn't complete until the controller finishes deregistering
targets, deleting the ALB, deleting the target group, and finally removing
the finalizer — all real AWS API calls, not instant. `helm_release` has
`wait = true` with a 300s timeout, so if AWS-side teardown takes longer, the
destroy errors out even though the uninstall was actually issued.

This is also why `helm_release.argocd` must `depends_on = [helm_release.alb_controller]`
— on destroy, Terraform reverses dependency order, so the controller stays
alive long enough to actually do this cleanup. Don't remove that dependency.

**Manual fix when it times out:**
1. Confirm the ALB is actually gone in AWS (it usually is — the timeout is on
   the *wait*, not the uninstall):
   ```
   aws elbv2 describe-load-balancers --query "LoadBalancers[?contains(LoadBalancerName,'<name>')]"
   ```
2. If the ALB is gone but the Ingress object is still stuck `Terminating`:
   ```
   kubectl get ingress -n argocd argocd-server -o yaml | grep -A3 -E "deletionTimestamp|finalizers"
   kubectl patch ingress argocd-server -n argocd -p '{"metadata":{"finalizers":[]}}' --type=merge
   ```
   Only do this once the ALB is confirmed deleted — otherwise you orphan a
   real ALB that Terraform no longer tracks.
3. Re-run destroy. If it then errors with the release not found (since Helm
   likely already finished uninstalling), drop the stale state entry and
   continue:
   ```
   terraform state rm helm_release.argocd
   ```

## 6. EKS managed node group deletion is just slow (no action needed)

**Symptom:** `aws_eks_node_group.this[0]: Still destroying...` for 5+ minutes.

**Root cause:** normal — AWS has to cordon/drain each node, evict pods,
terminate the underlying EC2 instances via the ASG, and deregister the node
group. Not bound by the Helm 300s timeout; the node group resource has a much
more generous default delete timeout. Let it run.

## 7. Node security group stuck destroying — orphaned VPC CNI ENI

**Symptom:**
```
module.eks.aws_security_group.node[0]: Still destroying... [03m+ elapsed]
```
(AWS rejects `DeleteSecurityGroup` with `DependencyViolation` under the hood;
Terraform retries silently for a while before surfacing an error.)

**Root cause:** the VPC CNI creates secondary ENIs per node for pod
networking. These are normally cleaned up by the CNI during a graceful node
drain, but if the EC2 instance terminates first, an ENI can be orphaned —
still referencing the node security group, blocking its deletion, even though
it's fully detached (`Status: available`, no `Attachment` block) and its
owning instance no longer exists.

**Manual fix:**
```
aws ec2 describe-network-interfaces --filters Name=group-id,Values=<sg-id>
# for any ENI with "Status": "available" and an instance ID that no longer exists:
aws ec2 delete-network-interface --network-interface-id <eni-id>
```
Terraform's destroy retry loop on the security group picks this up
automatically — no need to manually re-trigger destroy.

## 8. VPC destroy hangs — orphaned ALB-controller-managed security groups

**Symptom:** `module.vpc.aws_vpc.this[0]: Still destroying...` for minutes,
with no obvious Terraform-managed resource left to explain it.

**Root cause:** the AWS Load Balancer Controller creates and manages two
kinds of security groups entirely outside Terraform's knowledge — Terraform
never created them, so it never tries to delete them on destroy:
- a **shared backend SG** (`[k8s] Shared Backend SecurityGroup for LoadBalancer`,
  named like `k8s-traffic-<cluster>-...`) — one per cluster, attached to
  worker nodes so ALB traffic can reach pods, shared across all Ingresses.
- a **per-ALB managed SG** (`[k8s] Managed SecurityGroup for LoadBalancer`,
  named like `k8s-<namespace>-<ingress>-...`) — created per Ingress/ALB.

Both are normally cleaned up by the controller's own reconciliation when the
Ingress/ALB is deleted. But once the controller pod (and the node group it
ran on) is already destroyed, nothing is left to do that cleanup, and they
sit there permanently, blocking `DeleteVpc` since AWS won't delete a VPC
while any non-default security group still exists in it.

(The `default` SG is *not* the problem — AWS removes that automatically as
part of `DeleteVpc`. Don't try to delete it manually.)

**Manual fix:** find and check them:
```
aws ec2 describe-security-groups --filters Name=vpc-id,Values=<vpc-id> --query "SecurityGroups[].{ID:GroupId,Name:GroupName,Desc:Description}" --output table
```
Delete the non-default ones directly (by this point there should be no ENIs
left attached):
```
aws ec2 delete-security-group --group-id <sg-id>
```
If one errors with `DependencyViolation`, run the same ENI check as in #7 on
that specific SG ID first. Once both are gone, the VPC destroy unblocks.
