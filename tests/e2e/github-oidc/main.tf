# IAM role that .github/workflows/e2e.yml assumes through GitHub OIDC.
#
# Apply once, preferably in a sandbox account: the e2e test needs broad EC2
# access and must be able to create IAM roles for the test instances.
#
#   terraform init && terraform apply -var github_repository=<owner>/<repo>
#
# Then store the role_arn output as the AWS_E2E_ROLE_ARN repository secret.

terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "github_repository" {
  type        = string
  description = "GitHub repository allowed to assume the role, as owner/name"
}

variable "create_oidc_provider" {
  type        = bool
  description = "Create the GitHub OIDC provider. Set false if the account already has one for token.actions.githubusercontent.com."
  default     = true
}

provider "aws" {
  region = var.region
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account = data.aws_caller_identity.current.account_id
  iam_arn = "arn:${data.aws_partition.current.partition}:iam::${local.account}"
  # Every IAM resource the e2e test creates is named e2e-* (see tests/e2e/main.tf).
  e2e_role             = "${local.iam_arn}:role/e2e-*"
  e2e_instance_profile = "${local.iam_arn}:instance-profile/e2e-*"
  e2e_policy           = "${local.iam_arn}:policy/e2e-*"
}

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Any branch of this repository (manual and scheduled runs). Pull requests
    # from forks cannot get the token: the workflow only runs on dispatch/schedule.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repository}:ref:refs/heads/*"]
    }
  }
}

data "aws_iam_policy_document" "e2e" {
  statement {
    sid       = "Ec2"
    actions   = ["ec2:*"]
    resources = ["*"]
  }

  statement {
    sid = "Ssm"
    actions = [
      "ssm:SendCommand",
      "ssm:GetCommandInvocation",
      "ssm:ListCommandInvocations",
      "ssm:DescribeInstanceInformation",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "BackupBucket"
    actions   = ["s3:*"]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::auto-ec2-e2e-*"]
  }

  statement {
    sid       = "ListBuckets"
    actions   = ["s3:ListAllMyBuckets", "s3:GetBucketLocation"]
    resources = ["*"]
  }

  statement {
    sid       = "Dlm"
    actions   = ["dlm:*"]
    resources = ["*"]
  }

  statement {
    sid = "IamForTestResources"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:TagRole", "iam:UntagRole",
      "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:ListInstanceProfilesForRole",
      "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile", "iam:GetInstanceProfile",
      "iam:TagInstanceProfile", "iam:UntagInstanceProfile",
      "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile",
      "iam:CreatePolicy", "iam:DeletePolicy", "iam:GetPolicy", "iam:GetPolicyVersion",
      "iam:ListPolicyVersions", "iam:TagPolicy", "iam:UntagPolicy",
    ]
    resources = [local.e2e_role, local.e2e_instance_profile, local.e2e_policy]
  }

  # Test roles may only get the AWS policies the module uses, plus its own e2e-* policies.
  statement {
    sid       = "AttachKnownPolicies"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = [local.e2e_role]
    condition {
      test     = "ArnLike"
      variable = "iam:PolicyARN"
      values = [
        "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore",
        "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole",
        local.e2e_policy,
      ]
    }
  }

  statement {
    sid       = "PassTestRoles"
    actions   = ["iam:PassRole"]
    resources = [local.e2e_role]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com", "dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "e2e" {
  name                 = "github-auto-ec2-setup-e2e"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 7200
}

resource "aws_iam_role_policy" "e2e" {
  name   = "e2e"
  role   = aws_iam_role.e2e.id
  policy = data.aws_iam_policy_document.e2e.json
}

output "role_arn" {
  description = "Store as the AWS_E2E_ROLE_ARN repository secret"
  value       = aws_iam_role.e2e.arn
}
