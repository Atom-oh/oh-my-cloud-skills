// The one risk table for iac-diff-dash. Pure: no Claude Code APIs, no Node APIs.
//
//   high   delete/replace of a stateful type, IAM delete, CloudFormation `replace`
//   medium any other delete, `replace?`, Terraform replace of a non-stateful type
//   low    create and in-place update
import type { Risk, RawChange } from './model.ts'

// Edit this list to change which resource types count as stateful.
export const STATEFUL_TYPES = new Set([
  // Terraform
  'aws_db_instance',
  'aws_rds_cluster',
  'aws_dynamodb_table',
  'aws_s3_bucket',
  'aws_ebs_volume',
  'aws_efs_file_system',
  'aws_kms_key',
  'aws_cognito_user_pool',
  'aws_eks_cluster',
  'aws_cloudfront_distribution',
  'aws_route53_zone',
  'aws_secretsmanager_secret',
  'aws_ssm_parameter',
  // CloudFormation
  'AWS::RDS::DBInstance',
  'AWS::RDS::DBCluster',
  'AWS::DynamoDB::Table',
  'AWS::DynamoDB::GlobalTable',
  'AWS::S3::Bucket',
  'AWS::EC2::Volume',
  'AWS::EFS::FileSystem',
  'AWS::KMS::Key',
  'AWS::Cognito::UserPool',
  'AWS::EKS::Cluster',
  'AWS::CloudFront::Distribution',
  'AWS::Route53::HostedZone',
  'AWS::SecretsManager::Secret',
  'AWS::SSM::Parameter',
])

export function isStateful(type: string): boolean {
  return STATEFUL_TYPES.has(type)
}

function isIam(type: string): boolean {
  return type.startsWith('aws_iam_') || type.startsWith('AWS::IAM::')
}

export function assessRisk(c: RawChange): { risk: Risk; reasons: string[] } {
  const stateful = isStateful(c.type)
  switch (c.action) {
    case 'delete':
      if (stateful) return { risk: 'high', reasons: [`stateful resource ${c.type} is deleted`] }
      if (isIam(c.type)) return { risk: 'high', reasons: [`IAM resource ${c.type} is deleted`] }
      return { risk: 'medium', reasons: [`${c.type} is deleted`] }
    case 'replace':
      if (c.source === 'cloudformation') {
        return { risk: 'high', reasons: [`${c.type} is replaced (Replacement: True)`] }
      }
      if (stateful) return { risk: 'high', reasons: [`stateful resource ${c.type} is replaced`] }
      return { risk: 'medium', reasons: [`${c.type} is replaced`] }
    case 'replace?':
      return { risk: 'medium', reasons: [`${c.type} may be replaced (Replacement: Conditional)`] }
    default:
      return { risk: 'low', reasons: [] }
  }
}
