variable "vpc_name" {
  type = string
}
variable "cluster_name" {
  type = string
}
variable "cidr_range" {
  type = string
}
variable "azs" {
  type = list(string)
}
variable "public_subnets" {
  type = list(string)
}
variable "private_subnets" {
  type = list(string)
}
variable "database_subnets" {
  type = list(string)
}
variable "create_database_subnet_group" {
  type = bool
}
variable "create_database_subnet_route_table" {
  type = bool
}
variable "enable_nat_gateway" {
  type        = bool
}
variable "single_nat_gateway" {
  type        = bool
}
variable "enable_vpn_gateway" {
  type        = bool
}
variable "enable_dns_hostnames" {
  type        = bool
}
variable "enable_dns_support" {
  type        = bool
}

variable "flow_logs_s3_bucket" {
  type = string
}