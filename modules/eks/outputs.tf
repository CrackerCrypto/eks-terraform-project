output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "aws_lbc_role_arn" {
  value = module.load_balancer_controller_irsa.arn
}