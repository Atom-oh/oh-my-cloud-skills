# Plan formats, action mapping and risk table

The single canonical description of what iac-diff-dash reads and how it classifies
it. It is derived from `hooks/lib/adapters/terraform.ts`,
`hooks/lib/adapters/cloudformation.ts`, `hooks/lib/model.ts` and
`hooks/lib/risk.ts`; update it together with those files and the filters in
`SKILL.md`, which repeat the action mapping. The pane and the `iac-diff-status`
skill use the same rules.

## Format detection

`detectFormat` in `model.ts`, in this order:

1. A JSON object whose `resource_changes` is an array is a Terraform plan.
2. One with no `resource_changes` key, a string `format_version`, and either a
   `planned_values` object or a string `terraform_version` with no `values` key, is a
   Terraform plan with no changes. `terraform show -json` omits `resource_changes`
   for a configuration with no resources (seen with Terraform 1.15.7); the state
   form of `terraform show -json` has `values` instead and is not a plan.
3. One whose `Changes` is an array is a CloudFormation change set.
4. Anything else is "unrecognized plan format".

## Plan warnings

A loaded plan can carry warnings: fixed text built from enum values and counts, never
from plan text. The pane shows each as a yellow line under the header; the status
line shows the first after the summary (` · ⚠ <warning>`).

| Warning | When |
|---|---|
| `plan errored` | Terraform `errored` is `true` |
| `plan incomplete` | Terraform `complete` is `false` |
| `change set is partial (NextToken present)` | the change set has a non-empty string `NextToken` (more pages of changes exist) |
| `N change(s) with unrecognized actions were not classified` | entries whose actions the adapter does not know (below) |

## Terraform: `terraform show -json <planfile>`

Read only `resource_changes[]` entries (`adapters/terraform.ts`); a missing
`resource_changes` key is an empty list when `format_version` is a string:

| Field | Use |
|---|---|
| `mode` | `data` entries are skipped |
| `change.actions` | joined with `,` and mapped below |
| `address`, `type` | must both be strings, else the entry is skipped |
| `action_reason` (on the entry, else under `change`) | kept only for a replace, as a reason |

| `change.actions` | Action |
|---|---|
| `create` | create |
| `update` | update |
| `delete` | delete |
| `delete,create` or `create,delete` | replace |
| `no-op`, `read`, `forget` | skipped |
| anything else (for example `create,forget`, or not an array) | not classified; counted in the unrecognized-actions warning |

Never read or print `change.before` or `change.after`.

## CloudFormation: `aws cloudformation describe-change-set` JSON

Before the changes, the top-level fields:

- `Status` absent or `CREATE_COMPLETE`: read the changes.
- `Status` `FAILED` with a `StatusReason` containing "didn't contain changes" or
  "No updates are to be performed" (any case): an empty change set.
- Any other `Status`: the change set is not ready. The pane shows
  `change set status <Status> — not ready` instead of a plan; a value outside the
  documented set (`CREATE_PENDING`, `CREATE_IN_PROGRESS`, `CREATE_COMPLETE`,
  `DELETE_PENDING`, `DELETE_IN_PROGRESS`, `DELETE_COMPLETE`, `DELETE_FAILED`,
  `FAILED`) is shown as `unrecognized`.
- `NextToken` a non-empty string: the partial warning above.

Then read only `Changes[]` entries with `Type` `Resource` and a `ResourceChange`
object (`adapters/cloudformation.ts`). `LogicalResourceId` and `ResourceType` must be
strings, else the entry is skipped.

| `ResourceChange.Action` | `Replacement` | Action |
|---|---|---|
| `Add` | any | create |
| `Remove` | any | delete |
| `Import` | any | update |
| `Dynamic` | any | replace? |
| `Modify` | `True` | replace |
| `Modify` | `False`, absent or null | update |
| `Modify` | `Conditional` or any other value | replace? |
| `SyncWithActual` | | skipped (only CloudFormation metadata changes) |
| anything else | | not classified; counted in the unrecognized-actions warning |

`replace?` means `Replacement: Conditional` (or a `Dynamic` action, or a
`Replacement` value the adapter does not know). Never read or print
`BeforeContext`, `AfterContext` or `Details[].Target` values.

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

Then a nested stack: a change other than create to `AWS::CloudFormation::Stack` is
at least medium (a high row stays high), with the first reason
`nested stack: its changes are not in this file`. Its own changes are in a separate
change set.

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

## Text sanitizing

`buildPlan` classifies on the raw type, then cleans every text field once
(`hooks/lib/sanitize.ts`): escape sequences, control characters and bidi overrides
removed, tabs,
newlines and U+2028/U+2029 turned into spaces, whitespace collapsed. Caps: address
200 characters, type 120, Terraform reason 120, risk reason 200 (cut with `…`).

## Order and summary

`buildPlan` sorts high, then medium, then low; inside a band the order is the plan's
own. The summary line (`summaryLine`) lists non-zero counts in the order replace,
replace?, delete, update, create, as `iac: 1 replace, 2 delete` or `iac: no changes`.
The pane shows, under the summary, a dim line with the shown plan's file name (the
last 60 characters), its load time and its kind, then the warnings, then only high
and medium changes, as `<action> <type> <address>` with the first reason.
