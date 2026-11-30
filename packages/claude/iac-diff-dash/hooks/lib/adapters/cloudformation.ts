// CloudFormation change-set adapter: `aws cloudformation describe-change-set` output -> RawChange[].
// Pure function. Copies only logical id, resource type and action; never
// BeforeContext/AfterContext or Details[].Target values, which may hold secrets.
import type { Action, RawChange } from '../model.ts'

type Rec = Record<string, unknown>

function isRec(v: unknown): v is Rec {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

/** The action, `skip` for a known non-change, or null for an Action this adapter does not know. */
function mapAction(rc: Rec): Action | 'skip' | null {
  switch (rc.Action) {
    case 'Add':
      return 'create'
    case 'Remove':
      return 'delete'
    case 'Import':
      return 'update'
    case 'Dynamic':
      return 'replace?'
    case 'SyncWithActual':
      return 'skip' // only CloudFormation metadata changes
    case 'Modify':
      if (rc.Replacement === 'True') return 'replace'
      if (rc.Replacement === undefined || rc.Replacement === null || rc.Replacement === 'False') return 'update'
      return 'replace?' // Conditional, or a value this adapter does not know
    default:
      return null
  }
}

// `Status` values from the describe-change-set reference; anything else is never echoed.
const STATUSES = new Set([
  'CREATE_PENDING',
  'CREATE_IN_PROGRESS',
  'CREATE_COMPLETE',
  'DELETE_PENDING',
  'DELETE_IN_PROGRESS',
  'DELETE_COMPLETE',
  'DELETE_FAILED',
  'FAILED',
])

// A FAILED change set with one of these reasons only found nothing to change.
const NO_CHANGES_RE = /didn't contain changes|no updates are to be performed/i

export type ChangeSetParse = {
  changes: RawChange[]
  unrecognized: number
  warnings: string[]
  // Why the change set cannot be read as a plan, or null when it can.
  notReady: string | null
}

export function parseChangeSetDetailed(json: unknown): ChangeSetParse {
  const changes = isRec(json) ? json.Changes : undefined
  if (!Array.isArray(changes)) throw new Error('not a change set')
  const doc = json as Rec
  let notReady: string | null = null
  if (doc.Status !== undefined && doc.Status !== 'CREATE_COMPLETE') {
    const empty = doc.Status === 'FAILED' && typeof doc.StatusReason === 'string' && NO_CHANGES_RE.test(doc.StatusReason)
    if (!empty) {
      const name = typeof doc.Status === 'string' && STATUSES.has(doc.Status) ? doc.Status : 'unrecognized'
      notReady = `change set status ${name} — not ready`
    }
  }
  const warnings: string[] = []
  if (typeof doc.NextToken === 'string' && doc.NextToken !== '') warnings.push('change set is partial (NextToken present)')
  const out: RawChange[] = []
  let unrecognized = 0
  for (const entry of changes) {
    if (!isRec(entry) || entry.Type !== 'Resource' || !isRec(entry.ResourceChange)) continue
    const rc = entry.ResourceChange
    const action = mapAction(rc)
    if (action === 'skip') continue
    if (action === null) {
      unrecognized++
      continue
    }
    if (typeof rc.LogicalResourceId !== 'string' || typeof rc.ResourceType !== 'string') continue
    out.push({ source: 'cloudformation', address: rc.LogicalResourceId, type: rc.ResourceType, action })
  }
  return { changes: out, unrecognized, warnings, notReady }
}

export function parseChangeSet(json: unknown): RawChange[] {
  return parseChangeSetDetailed(json).changes
}
