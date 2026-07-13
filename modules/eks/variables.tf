variable "cluster_name" {
  type = string
}
variable "endpoint_public_access" {
  type = bool
}

variable "access_cidrs" {
  type = list(string)
}

variable "vpc_id" {
  type = string
}
variable "private_subnets" {
  type = list(string)
}

variable "argocd_hostname" {
  type = string
}
variable "argocd_certificate_arn" {
  type = string
}

variable "qa_role" {
  type = string
}

variable "prod_role" {
  type = string
}

variable "external_secrets" {
  type = string
}