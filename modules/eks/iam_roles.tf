# Prod node role
resource "aws_iam_role" "karpenter_node_prod" {
  name = "${var.prod_role}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action = "sts:AssumeRole"
    }]
  })

  # Optional but recommended: permissions boundary that prevents this
  # role from ever being granted access to QA-tagged resources.
  # permissions_boundary = aws_iam_policy.prod_node_boundary.arn

  tags = merge(local.tags, { Environment = "prod" })
}

resource "aws_iam_role_policy_attachment" "karpenter_node_prod" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ])
  role       = aws_iam_role.karpenter_node_prod.name
  policy_arn = each.value
}

resource "aws_iam_instance_profile" "karpenter_node_prod" {
  name = "${var.prod_role}-Profile"
  role = aws_iam_role.karpenter_node_prod.name
}

# Repeat all three resources for QA, swapping "prod" → "qa".
resource "aws_iam_role" "karpenter_node_qa" {
  name = "${var.qa_role}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action = "sts:AssumeRole"
    }]
  })

  # permissions_boundary = 
  tags = merge(local.tags, { Environment = "qa" })
}

resource "aws_iam_role_policy_attachment" "karpenter_node_qa" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ])
  role = aws_iam_role.karpenter_node_qa.name
  policy_arn = each.value
}

resource "aws_iam_instance_profile" "karpenter_node_qa" {
  name = "${var.qa_role}-Profile"
  role = aws_iam_role.karpenter_node_qa.name
}

resource "aws_iam_role_policy" "karpenter_controller_passrole" {
  name = "passrole-additional-node-roles"
  role = module.karpenter.iam_role_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "iam:PassRole"
      Resource = [
        aws_iam_role.karpenter_node_prod.arn,
        aws_iam_role.karpenter_node_qa.arn,
      ]
    }]
  })
}

# IAM roles for accessing Secrets from Secrets Manager
resource "aws_iam_role" "external_secrets_role" {
  name = "external-secrets"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_policy" "external_secrets_policy" {
  name = "external-secrets-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "secretsmanager:GetSecretValue",
        "secretsmanager:DescribeSecret"
      ]
      Resource = "arn:aws:secretsmanager:ap-south-1:602863412859:secret:qa/komtrol/*"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "external_secrets" {
  role = aws_iam_role.external_secrets_role.name
  policy_arn = aws_iam_policy.external_secrets_policy.arn
}

# Attached with the ESO Service account
resource "aws_eks_pod_identity_association" "external_secrets" {
  cluster_name = module.eks.cluster_name
  namespace = "external-secrets"
  service_account = "external-secrets"
  role_arn = aws_iam_role.external_secrets_role.arn
}

# IAM role created for S3 access
resource "aws_iam_role" "komtrol_plus_s3_role" {
  name = "komtrol-plus-s3-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com"}
      Action = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_policy" "komtrol_plus_s3_access_policy" {
  name = "komtrol-plus-s3-access-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "s3:GetObject",
        "s3:PutObject",
        "s3:ListBucket"
      ]
      Resource = [
        "arn:aws:s3:::komtrol-plus-demo",
        "arn:aws:s3:::komtrol-plus-demo/*"
      ]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "komtrol_plus_s3" {
  policy_arn = aws_iam_policy.komtrol_plus_s3_access_policy.arn
  role = aws_iam_role.komtrol_plus_s3_role.name
}

resource "aws_eks_pod_identity_association" "komtrol_plus_s3_sa" {
  cluster_name = module.eks.cluster_name
  namespace = "komtrol-plus-qa"
  service_account = "komtrol-plus-s3-sa"
  role_arn = aws_iam_role.komtrol_plus_s3_role.arn
}