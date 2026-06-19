generate "versions" {
  path = "versions.tf"
  if_exists = "skip"
  contents = <<EOF
terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
      version = "~> 6.46"
    }
    kubernetes = {
      source = "hashicorp/kubernetes"
      version = "~> 2.31"
    }
    helm = {
      source = "hashicorp/helm"
      version = "~> 2.16"
    }
  }
}
EOF
}

generate "provider"{
  path = "provider.tf"
  if_exists = "overwrite_terragrunt"
  contents = <<EOF
provider "aws" {
  region = "ap-south-1"
}
EOF
}

generate "backend.tf" {
  path = "backend.tf"
  if_exists = "overwrite_terragrunt"
  contents = <<EOF
terraform {
  backend "s3" {
    bucket = "lexplosion-infrastructure-as-code"
    key = "${path_relative_to_include()}/terraform.tfstate"
    region = "ap-south-1"
  }
}
EOF
}