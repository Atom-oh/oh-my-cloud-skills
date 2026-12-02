// Handwritten Terraform plan JSON covering AWS types. Only fields the adapter reads
// (plus before/after so the secret-leak test is meaningful). `action_reason` sits on
// the resource_change entry, as in real `terraform show -json` output.
export default {
  format_version: '1.2',
  terraform_version: '1.15.7',
  resource_changes: [
    {
      address: 'aws_db_instance.main',
      mode: 'managed',
      type: 'aws_db_instance',
      name: 'main',
      change: { actions: ['delete'], before: { master_credential: 'SECRET-VALUE' }, after: null, after_sensitive: false },
    },
    {
      address: 'aws_instance.web',
      mode: 'managed',
      type: 'aws_instance',
      name: 'web',
      action_reason: 'replace_because_cannot_update',
      change: {
        actions: ['delete', 'create'],
        before: { user_data: 'SECRET-VALUE' },
        after: { user_data: 'SECRET-VALUE-2' },
        after_sensitive: { user_data: true },
      },
    },
    {
      address: 'aws_lambda_function.cbd',
      mode: 'managed',
      type: 'aws_lambda_function',
      name: 'cbd',
      action_reason: 'replace_because_tainted',
      change: { actions: ['create', 'delete'] },
    },
    {
      address: 'aws_s3_bucket.logs',
      mode: 'managed',
      type: 'aws_s3_bucket',
      name: 'logs',
      change: { actions: ['create'], before: null, after: { tags: { token: 'SECRET-VALUE' } } },
    },
    {
      address: 'aws_security_group.web',
      mode: 'managed',
      type: 'aws_security_group',
      name: 'web',
      change: { actions: ['update'] },
    },
    {
      address: 'data.aws_ami.al2023',
      mode: 'data',
      type: 'aws_ami',
      name: 'al2023',
      change: { actions: ['read'] },
    },
    {
      address: 'aws_iam_role.renamed',
      previous_address: 'aws_iam_role.old',
      mode: 'managed',
      type: 'aws_iam_role',
      name: 'renamed',
      change: { actions: ['no-op'] },
    },
    {
      address: 'aws_dynamodb_table.orphan',
      mode: 'managed',
      type: 'aws_dynamodb_table',
      name: 'orphan',
      change: { actions: ['forget'] },
    },
    {
      address: 'aws_vpc.same',
      mode: 'managed',
      type: 'aws_vpc',
      name: 'same',
      change: { actions: ['no-op'] },
    },
    {
      // A data-mode entry with a delete-shaped action must still be omitted.
      address: 'data.aws_caller_identity.me',
      mode: 'data',
      type: 'aws_caller_identity',
      name: 'me',
      change: { actions: ['delete'] },
    },
  ],
}
