---
title: "IaC changes in the conversation"
---

# IaC changes in the conversation

Use the read-only `iac-diff-status` skill when you want the plan's changes as text.
Have the path of a saved Terraform plan, a `terraform show -json` file or a
CloudFormation/CDK change-set JSON file ready.

## Read one report {#read}

1. Select `iac-diff-dash:iac-diff-status` and name the file. For a binary Terraform
   plan, also name the directory it was made in.
2. The skill runs a values-free filter over the file. It prints one row per change
   with the action, type and address, and never prints before or after values.
3. Read the report: a summary line, any warnings, high-risk changes, medium-risk
   changes, then the count of low-risk changes.

## Interpret the risk {#interpret}

High risk means a stateful resource is deleted or replaced, an IAM resource is
deleted, or CloudFormation replaces a resource. A nested stack row other than a
create is at least medium, because its own changes are not in this file. Warnings
mark a plan that errored or is incomplete, a change set with more pages, and actions
the skill does not know. The report is informational; it does not approve the plan.

## When the report fails {#lookup}

The skill stops instead of printing the file when the file is not a plan or change
set, a change set is not ready, or `terraform show` fails. It never creates a plan or
change set for you. To watch a plan in the Claude Code pane, follow the
[dashboard guide](/docs/iac-diff-dash/overview#how-it-runs).
