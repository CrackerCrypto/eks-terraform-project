# EKS Secrets Envelope Encryption (KMS)

## What "encryption at rest" already happens, and what's missing

EKS already encrypts the underlying etcd storage volumes with an AWS-managed
key by default — that's not configurable and not what this document is about.
It protects against someone stealing the physical disk. It does **not**
protect against:

- Someone with access to an **etcd snapshot/backup** (AWS support, a
  misconfigured backup destination, a compromised control-plane component).
- Anyone who can read raw objects out of etcd directly (bypassing the
  Kubernetes API's RBAC).

`kubectl get secret foo -o yaml` shows a base64 value either way — encryption
at rest is about what's sitting in etcd's data files on disk, not about
`kubectl` access. RBAC is still your first line of defense for "who can read
this secret via the API." KMS envelope encryption is the second line: it
protects the raw storage layer underneath the API.

**Envelope encryption** is the fix: EKS encrypts the *content* of every
`Secret` object with a customer-managed KMS key before etcd ever writes it to
disk. Even a raw etcd snapshot only contains ciphertext; decrypting it
requires calling KMS, which you control.

## Why it's worth doing

- **Defense in depth.** A second layer independent of Kubernetes RBAC.
- **Instant kill switch.** Disable or delete grants on the KMS key and every
  Secret in the cluster becomes unreadable immediately — even to someone who
  already has cluster-admin, an etcd snapshot, or a stolen `kubeconfig`.
- **Audit trail.** Every encrypt/decrypt call is logged in CloudTrail —
  you get a record of exactly when secrets were accessed, not just when the
  Kubernetes API was called.
- **Compliance.** SOC2, HIPAA, and PCI-DSS controls typically require
  customer-managed encryption keys for sensitive data, not just AWS-managed
  defaults.
- **Cost is negligible.** ~$1/month per KMS key plus $0.03 per 10,000
  requests. For a single cluster this is a rounding error.

## The cost/complexity you're taking on

- **Deleting the KMS key is unrecoverable.** If the key is deleted (even
  after the 7–30 day waiting window), every Secret encrypted with it becomes
  permanently unreadable — this includes things like the `aws-auth`-adjacent
  service account tokens, TLS secrets, ArgoCD's own admin secret, etc.
  Treat the key like you'd treat a root credential: restrict who can delete
  it, and never set a short deletion window.
- **Not retroactive.** Turning this on only encrypts Secrets from that point
  forward (new writes and any Secret that gets rewritten). Anything already
  sitting in etcd stays under the old encryption until it's rewritten once.

## How to enable it in this repo

You're using `terraform-aws-modules/eks/aws` v21, which has this built in.
The module already vendors a KMS submodule and defaults `create_kms_key =
true` — but it only actually creates and wires up the key if you set
`encryption_config`, which today is left `null` in `modules/eks/main.tf`
(confirmed by reading the vendored module source: `enable_encryption_config =
var.encryption_config != null`). That's why no key exists right now.

Minimal change, in `modules/eks/main.tf` inside `module "eks" { ... }`:

```hcl
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.22.0"

  # ...existing config...

  encryption_config = {
    resources = ["secrets"]
  }
}
```

That's it — the module will:
1. Create a dedicated CMK aliased to the cluster (`kms_key_aliases` if you
   want a friendly name, e.g. `["eks/${var.cluster_name}"]`).
2. Attach the necessary `kms:Encrypt`/`Decrypt`/`DescribeKey`/`ListGrants`
   permissions to the cluster IAM role automatically
   (`attach_encryption_policy` defaults to `true`).
3. Set the cluster's `encryption_config` block to use that key for the
   `secrets` resource type.

Optional but recommended hardening on the same block:
```hcl
  kms_key_administrators = ["<your IAM user/role ARN>"]  # defaults to the caller's identity if omitted
  kms_key_deletion_window_in_days = 30                    # max safety margin, avoid a short window
  kms_key_aliases = ["eks/${var.cluster_name}"]
```

## After applying

Existing Secrets (there won't be many yet, since this cluster is still in
dev) won't be encrypted with the new key until rewritten. To force it once,
after the KMS key is live:

```bash
kubectl get secrets --all-namespaces -o json | kubectl replace -f -
```

This is a good one-time step to run right after enabling it, while the
cluster is still low-stakes — no need to worry about doing it later under
production load.
