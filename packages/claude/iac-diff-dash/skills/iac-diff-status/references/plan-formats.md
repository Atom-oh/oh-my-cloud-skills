# Plan formats, action mapping and risk table

The single canonical description of what iac-diff-dash reads and how it classifies
it. It is derived from `hooks/lib/adapters/terraform.ts`,
`hooks/lib/adapters/cloudformation.ts`, `hooks/lib/model.ts` and
`hooks/lib/risk.ts`; update it together with those files. The pane and the
`iac-diff-status` skill use the same rules.

## Format detection

`detectFormat` in `model.ts`: a JSON object whose `resource_changes` is an array is a
Terraform plan; otherwise one whose `Changes` is an array is a CloudFormation change
set; anything else is "unrecognized plan format".

## Terraform: `terraform show -json <planfile>`

Read only `resource_changes[]` entries (`adapters/terraform.ts`):

| Field | Use |
|---|---|
| `mode` | `data` entries are skipped |
| `address`, `type` | must both be strings, else the entry is skipped |
| `change.actions` | joined with `,` and mapped below |
| `action_reason` (on the entry, else under `change`) | kept only for a replace, as a reason |

| `change.actions` | Action |
|---|---|
| `create` | create |
| `update` | update |
| `delete` | delete |
| `delete,create` or `create,delete` | replace |
| `no-op`, `read`, `forget`, anything else | skipped |

Never read or print `change.before` or `change.after`.

## CloudFormation: `aws cloudformation describe-change-set` JSON

Read only `Changes[]` entries with `Type` `Resource` and a `ResourceChange` object
(`adapters/cloudformation.ts`). `LogicalResourceId` and `ResourceType` must be
strings, else the entry is skipped.

| `ResourceChange.Action` | `Replacement` | Action |
|---|---|---|
| `Add` | any | create |
| `Remove` | any | delete |
| `Import` | any | update |
| `Dynamic` | any | replace? |
| `Modify` | `True` | replace |
| `Modify` | `Conditional` | replace? |
| `Modify` | `False` or absent | update |
| anything else | | skipped |

`replace?` means `Replacement: Conditional` (or a `Dynamic` action). Never read or
print `BeforeContext`, `AfterContext` or `Details[].Target` values.

## Risk table

`assessRisk` in `risk.ts`; the first matching row wins.

| Action | Condition | Risk | Reason text |
|---|---|---|---|
| delete | type is stateful | high | `stateful resource <type> is deleted` |
| delete | type starts `aws_iam_` or `AWS::IAM::` | high | `IAM resource <type> is deleted` |
| delete | other | medium | `<type> is deleted` |
| replace | CloudFormation | high | `<type> is replaced (Replacement: True)` |
| replace | Terraform, type is stateful | high | `stateful resource <type> is replaced` |
| replace | Terraform, other | medium | `<type> is replaced` |
| replace? | any | medium | `<type> may be replaced (Replacement: Conditional)` |
| create, update | any | low | none |

A Terraform `action_reason` on a replace is appended as a further reason.

### Stateful types

`STATEFUL_TYPES` in `risk.ts` (edit that list, then this one):

- Terraform: `aws_db_instance`, `aws_rds_cluster`, `aws_dynamodb_table`,
  `aws_s3_bucket`, `aws_ebs_volume`, `aws_efs_file_system`, `aws_kms_key`,
  `aws_cognito_user_pool`, `aws_eks_cluster`, `aws_cloudfront_distribution`,
  `aws_route53_zone`, `aws_secretsmanager_secret`, `aws_ssm_parameter`
- CloudFormation: `AWS::RDS::DBInstance`, `AWS::RDS::DBCluster`,
  `AWS::DynamoDB::Table`, `AWS::DynamoDB::GlobalTable`, `AWS::S3::Bucket`,
  `AWS::EC2::Volume`, `AWS::EFS::FileSystem`, `AWS::KMS::Key`,
  `AWS::Cognito::UserPool`, `AWS::EKS::Cluster`, `AWS::CloudFront::Distribution`,
  `AWS::Route53::HostedZone`, `AWS::SecretsManager::Secret`, `AWS::SSM::Parameter`

## Order and summary

`buildPlan` sorts high, then medium, then low; inside a band the order is the plan's
own. The summary line (`summaryLine`) lists non-zero counts in the order replace,
replace?, delete, update, create, as `iac: 1 replace, 2 delete` or `iac: no changes`.
The pane lists only high and medium changes, as `<action> <type> <address>` with the
first reason.
