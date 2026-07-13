locals {
  tags = {
    Project = var.cluster_name
  }
}

data "aws_ecrpublic_authorization_token" "token" {
  region = "us-east-1"
}

module "eks" {
  source = "terraform-aws-modules/eks/aws"
  version = "21.22.0"

  name = var.cluster_name
  kubernetes_version = "1.35"
  endpoint_public_access = var.endpoint_public_access
  endpoint_public_access_cidrs = var.access_cidrs
  endpoint_private_access = true

  vpc_id = var.vpc_id
  control_plane_subnet_ids = var.private_subnets
  subnet_ids = var.private_subnets

  compute_config = {
    enabled = false
  }

  enable_irsa = true
  enabled_log_types = ["api", "audit", "authenticator"]

  # Grant the identity running Terraform (the lexplosion_2nd_acc principal)
  # cluster-admin via an EKS access entry. Defaults to false in v21, which is
  # why kubectl returned 401 — the creator had no Kubernetes permissions.
  enable_cluster_creator_admin_permissions = true

  addons = {
    coredns = {
      most_recent = true
    }
    kube-proxy = {
      before_compute = true
      most_recent = true
    }
    vpc-cni = {
      before_compute = true
      # most_recent = true
      addon_version = "v1.22.2-eksbuild.1"
      service_account_role_arn = module.vpc_cni_irsa.arn
    }
    eks-pod-identity-agent = {
      before_compute = true
      most_recent = true
    }
    aws-ebs-csi-driver = {
      most_recent = true
      service_account_role_arn = module.ebs_csi_irsa.arn
    }
    metrics-server = {
      most_recent = true
    }
  }

  eks_managed_node_groups = {
    system = {
      ami_type = "AL2023_ARM_64_STANDARD"
      instance_types = ["t4g.medium"]

      min_size = 1
      max_size = 2
      desired_size = 2

      update_config = {
        max_unavailable_percentage = 33
      }

      labels = {
        role = "system"
        "karpenter.sh/controller" = "true"
      }

      taints = {
        dedicated = {
          key = "CriticalAddonsOnly"
          value = "true"
          effect = "NO_SCHEDULE"
        }
      }
    }
  }

  node_security_group_tags = {
    "karpenter.sh/discovery" = "${var.cluster_name}"
  }

  access_entries = {
    karpenter_node_prod = {
      principal_arn = aws_iam_role.karpenter_node_prod.arn
      type = "EC2_LINUX"
    }

    karpenter_node_qa = {
      principal_arn = aws_iam_role.karpenter_node_qa.arn
      type = "EC2_LINUX"
    }
  }
}

############# Adding Karpenter Operator ########################

module "karpenter" {
  source = "terraform-aws-modules/eks/aws//modules/karpenter"
  cluster_name = module.eks.cluster_name
  
  node_iam_role_use_name_prefix = false
  node_iam_role_name = "${var.cluster_name}-karpenter-node"
  create_pod_identity_association = true
  
  enable_inline_policy = true
  
  # Attach additional IAM policies to the Karpenter node IAM role
  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
}

#############################
# Karpenter Helm Chart manifest
#############################
# Upto implementing Karpenter using Helm Chart
# resource "helm_release" "karpenter" {
#   namespace = "kube-system"
#   name = "karpenter"
#   repository = "oci://public.ecr.aws/karpenter"
#   repository_username = data.aws_ecrpublic_authorization_token.token.user_name
#   repository_password = data.aws_ecrpublic_authorization_token.token.password
#   chart = "karpenter"
#   version = "1.13.0"
#   wait = false

#   depends_on = [
#     module.eks,
#     module.karpenter,
#     helm_release.alb_controller
#   ]

#   values = [
#     <<-EOT
#     nodeSelector:
#       karpenter.sh/controller: 'true'
#     dnsPolicy: Default
#     settings:
#       clusterName: ${module.eks.cluster_name}
#       clusterEndpoint: ${module.eks.cluster_endpoint}
#       interruptionQueue: ${module.karpenter.queue_name}
#     webhook:
#       enabled: false
#     tolerations:
#       - key: CriticalAddonsOnly
#         value: "true"
#         effect: NoSchedule
#     EOT
#   ]
# }