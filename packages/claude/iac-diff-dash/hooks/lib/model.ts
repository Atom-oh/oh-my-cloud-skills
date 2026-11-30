// Normalized model for iac-diff-dash: one Change per planned resource, whichever tool
// produced it. Types only; no imports, no Claude Code APIs, no Node APIs.

export type Source = 'terraform' | 'cloudformation'
// `replace?` is CloudFormation `Replacement: Conditional`.
export type Action = 'create' | 'update' | 'delete' | 'replace' | 'replace?'
export type Risk = 'high' | 'medium' | 'low'

export type Change = {
  source: Source
  address: string
  type: string
  action: Action
  risk: Risk
  reasons: string[]
}

// A change before risk assessment. `hint` is the source tool's own reason,
// e.g. Terraform `action_reason`.
export type RawChange = Omit<Change, 'risk' | 'reasons'> & { hint?: string }
