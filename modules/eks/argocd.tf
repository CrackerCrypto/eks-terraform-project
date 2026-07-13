resource "kubernetes_namespace" "argocd_namespace" {
  metadata {
    name = "argocd"
  }
}

resource "helm_release" "argocd" {
  repository = "https://argoproj.github.io/argo-helm"
  chart = "argo-cd"
  version = "9.6.0"
  name = "argocd"
  namespace = resource.kubernetes_namespace.argocd_namespace.metadata[0].name
  timeout = 900

  values = [
    <<-EOT
    global:
      nodeSelector:
        role: system
      tolerations:
        - key: CriticalAddonsOnly
          value: "true"
          effect: NoSchedule

    configs:
      params:
        server.insecure: true

    server:
      ingress:
        enabled: true
        controller: aws
        ingressClassName: alb
        hostname: ${var.argocd_hostname}
        aws:
          serviceType: ClusterIP
        annotations:
          alb.ingress.kubernetes.io/group.name: lexplosion-shared
          alb.ingress.kubernetes.io/scheme: internet-facing
          alb.ingress.kubernetes.io/target-type: ip
          alb.ingress.kubernetes.io/listen-ports: '[{"HTTPS":443}]'
          alb.ingress.kubernetes.io/certificate-arn: ${var.argocd_certificate_arn}
          alb.ingress.kubernetes.io/backend-protocol: HTTP
          alb.ingress.kubernetes.io/conditions.argocd-server: 
            '[{"field":"source-ip","sourceIpConfig":{"values": ${jsonencode(var.access_cidrs)}}}]'
    EOT
  ]

  depends_on = [helm_release.alb_controller]
}

resource "helm_release" "alb_controller" {
  name = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart = "aws-load-balancer-controller"
  namespace = "kube-system"
  version = "3.3.0"
  
  set {
    name = "region"
    value = "ap-south-1"
  }

  set {
    name = "vpcId"
    value = var.vpc_id
  }
  
  set {
    name = "clusterName"
    value = var.cluster_name
  }

  set {
    name = "serviceAccount.name"
    value = "aws-load-balancer-controller"
  }

  set {
    name = "nodeSelector.role"
    value = "system"
  }

  set {
    name = "tolerations[0].key"
    value = "CriticalAddonsOnly"
  }

  set {
    name = "tolerations[0].value"
    value = "true"
    type = "string"
  }

  set {
    name = "tolerations[0].effect"
    value = "NoSchedule"
  }

  set {
    name = "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = module.load_balancer_controller_irsa.arn
  }

  depends_on = [module.eks]
}