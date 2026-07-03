output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "aws_lbc_role_arn" {
  value = module.load_balancer_controller_irsa.arn
}

output "argocd-helm-path" {
  value = resource.helm_release.argocd.values
}

output "karpenter_queue_name" {
  value = module.karpenter.queue_name
}