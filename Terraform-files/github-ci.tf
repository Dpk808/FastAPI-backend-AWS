
# ============================================================
# GitHub Actions CI - AWS ECR
# Repository: Dpk808/Fastapi-backend-AWS-gitActions-SD
# Branch: main
# ============================================================

# 1. Existing GitHub OIDC Identity Provider

resource "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"

  client_id_list = [
    "sts.amazonaws.com"
  ]

  lifecycle {
    prevent_destroy = true
  }
}

# Import existing OIDC provider
import {
  to = aws_iam_openid_connect_provider.github
  id = "arn:aws:iam::730335513337:oidc-provider/token.actions.githubusercontent.com"
}


# 2. GitHub Actions IAM Trust Policy

data "aws_iam_policy_document" "github_assume" {
  statement {
    effect = "Allow"

    actions = [
      "sts:AssumeRoleWithWebIdentity"
    ]

    principals {
      type = "Federated"

      identifiers = [
        aws_iam_openid_connect_provider.github.arn
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"

      values = [
        "sts.amazonaws.com"
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"

      values = [
        "repo:Dpk808@209789931/Fastapi-backend-AWS-gitActions-SD@1492740793:ref:refs/heads/main"
      ]
    }
  }
}


# 3. Existing GitHub Actions IAM Role

resource "aws_iam_role" "github_actions" {
  name = "FastAPI-ECR-GitHubActions"

  assume_role_policy = data.aws_iam_policy_document.github_assume.json

  lifecycle {
    prevent_destroy = true
  }
}

# Import existing IAM role
import {
  to = aws_iam_role.github_actions
  id = "FastAPI-ECR-GitHubActions"
}


# 4. GitHub Actions ECR Permissions

data "aws_iam_policy_document" "github_ecr" {

  # ECR authentication
  statement {
    effect = "Allow"

    actions = [
      "ecr:GetAuthorizationToken"
    ]

    resources = ["*"]
  }

  # ECR image version lookup and upload
  statement {
    effect = "Allow"

    actions = [
      "ecr:DescribeImages",
      "ecr:BatchGetImage",
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage"
    ]

    resources = [
      aws_ecr_repository.app.arn
    ]
  }
}


# 5. Existing Inline IAM Policy

resource "aws_iam_role_policy" "github_ecr" {
  name = "FastAPI-ECR-GitHubActionsPolicy"

  role = aws_iam_role.github_actions.name

  policy = data.aws_iam_policy_document.github_ecr.json
}

# Import existing inline policy
import {
  to = aws_iam_role_policy.github_ecr
  id = "FastAPI-ECR-GitHubActions:FastAPI-ECR-GitHubActionsPolicy"
}


# 6. GitHub Actions Role ARN Output

output "github_actions_role_arn" {
  description = "IAM role assumed by GitHub Actions through OIDC"

  value = aws_iam_role.github_actions.arn
}
