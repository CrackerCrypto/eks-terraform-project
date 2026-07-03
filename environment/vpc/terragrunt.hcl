include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "../../modules/vpc" 
}

locals {
  config = yamldecode(file("${find_in_parent_folders("config.yaml")}"))
}

inputs = {
  vpc_name = local.config.vpc.name
  cidr_range = local.config.vpc.cidr_range

  azs = local.config.vpc.availability_zone
  public_subnets = local.config.vpc.public_subnet_cidr
  private_subnets = local.config.vpc.private_subnet_cidr
  database_subnets = local.config.vpc.database_subnet_cidr

  cluster_name = local.config.eks.cluster_name
  
  create_database_subnet_group = local.config.vpc.create_database_subnet_group
  create_database_subnet_route_table = local.config.vpc.create_database_subnet_route_table

  enable_nat_gateway = local.config.vpc.enable_nat_gateway
  single_nat_gateway = local.config.vpc.single_nat_gateway
  enable_vpn_gateway = local.config.vpc.enable_vpn_gateway

  enable_dns_hostnames = local.config.vpc.enable_dns_hostnames
  enable_dns_support   = local.config.vpc.enable_dns_support

  flow_logs_s3_bucket = local.config.vpc.flow_logs.bucket_name
}