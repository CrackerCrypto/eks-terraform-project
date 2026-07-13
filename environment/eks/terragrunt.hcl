include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "../../modules/eks"
}

# Only the kubernetes/helm provider *config* lives in the eks unit (the
# required_providers declaration stays in root.hcl's versions.tf, since a
# module may have only one required_providers block). This keeps the vpc unit
# from getting provider blocks that reference module.eks.
generate "k8s_providers" {
  path      = "k8s-providers.tf"
  if_exists = "overwrite_terragrunt"
  contents  = <<EOF
provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name]
  }
}

provider "helm" {
  kubernetes {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

    exec {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name]
    }
  }
}
EOF
}

dependency "vpc" {
  config_path = "../vpc"
  mock_outputs = {
    id = "vpc-123456sada2345"
    private_subnets = ["subnet-12678asfddsf12", "subnet-123456asf345u2"]
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init", "destroy"]
  skip_outputs = false
}

locals {
  config = yamldecode(file("${find_in_parent_folders("config.yaml")}"))
}

inputs = {
  endpoint_public_access = true
  cluster_name = local.config.eks.cluster_name
  access_cidrs = local.config.eks.access_cidrs

  vpc_id = dependency.vpc.outputs.id
  private_subnets = dependency.vpc.outputs.private_subnets

  argocd_hostname = local.config.eks.argocd_hostname
  argocd_certificate_arn = local.config.eks.argocd_certificate_arn

  qa_role = local.config.eks.iam_roles.qa
  prod_role = local.config.eks.iam_roles.prod
  
  external_secrets = local.config.eks.secrets.name
}