// CloudFormation change-set adapter: `aws cloudformation describe-change-set` output -> RawChange[].
// Pure function. Copies only logical id, resource type and action; never
// BeforeContext/AfterContext or Details[].Target values, which may hold secrets.
import type { Action, RawChange } from '../model.ts'

type Rec = Record<string, unknown>

function isRec(v: unknown): v is Rec {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function mapAction(rc: Rec): Action | null {
  switch (rc.Action) {
    case 'Add':
      return 'create'
    case 'Remove':
      return 'delete'
    case 'Import':
      return 'update'
    case 'Dynamic':
      return 'replace?'
    case 'Modify':
      if (rc.Replacement === 'True') return 'replace'
      if (rc.Replacement === 'Conditional') return 'replace?'
      return 'update' // "False" or absent
    default:
      return null
  }
}

export function parseChangeSet(json: unknown): RawChange[] {
  const changes = isRec(json) ? json.Changes : undefined
  if (!Array.isArray(changes)) throw new Error('not a change set')
  const out: RawChange[] = []
  for (const entry of changes) {
    if (!isRec(entry) || entry.Type !== 'Resource' || !isRec(entry.ResourceChange)) continue
    const rc = entry.ResourceChange
    const action = mapAction(rc)
    if (!action || typeof rc.LogicalResourceId !== 'string' || typeof rc.ResourceType !== 'string') continue
    out.push({ source: 'cloudformation', address: rc.LogicalResourceId, type: rc.ResourceType, action })
  }
  return out
}
