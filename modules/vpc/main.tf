module "flow_log" {
  source = "terraform-aws-modules/vpc/aws//modules/flow-log"
  
  name = "${var.vpc_name}-flow-log"
  vpc_id = module.vpc.vpc_id

  log_destination_type = "s3"
  log_destination = "arn:aws:s3:::${var.flow_logs_s3_bucket}"

  destination_options = {
    file_format = "parquet"
    hive_compatible_partitions = true
    per_hour_partition = true
  }
}

module "vpc" {
  source = "terraform-aws-modules/vpc/aws"
  version = "6.6.0"

  name = var.vpc_name
  cidr = var.cidr_range

  azs = var.azs
  public_subnets = var.public_subnets
  private_subnets = var.private_subnets
  database_subnets = var.database_subnets

  create_database_subnet_group = var.create_database_subnet_group
  create_database_subnet_route_table = var.create_database_subnet_route_table

  enable_nat_gateway = var.enable_nat_gateway
  single_nat_gateway = var.single_nat_gateway
  enable_vpn_gateway = var.enable_vpn_gateway

  enable_dns_hostnames = var.enable_dns_hostnames
  enable_dns_support = var.enable_dns_support

  tags = {
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }

  public_subnet_tags = {
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
    "kubernetes.io/role/elb" = "1"
  }

  private_subnet_tags = {
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
    "kubernetes.io/role/internal-els" = "1"
    "karpenter.sh/discovery" = "${var.cluster_name}"
  }
}