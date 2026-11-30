// Real output of `terraform show -json p` for a configuration with no resources
// (Terraform v1.15.7, `terraform {}` only, plan only). It has no `resource_changes` key.
// Generated fixture: regenerate with `terraform init && terraform plan -out=p &&
// terraform show -json p` in an empty scratch directory, do not hand-edit.
export default {
  "format_version": "1.2",
  "terraform_version": "1.15.7",
  "planned_values": { "root_module": {} },
  "configuration": { "root_module": {} },
  "timestamp": "2026-11-30T10:40:48Z",
  "applyable": false,
  "complete": true,
  "errored": false
}
