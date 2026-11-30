// Terraform plan adapter: `terraform show -json <plan>` output -> RawChange[].
// Pure function. Copies only address, type, action and the replace reason; never any
// before/after value, which may hold secrets.
import type { Action, RawChange } from '../model.ts'

type Rec = Record<string, unknown>

function isRec(v: unknown): v is Rec {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

// Known actions that change nothing destructive: skipped without a warning.
const KNOWN_SKIPPED = new Set(['no-op', 'read', 'forget'])

/** The action, `skip` for a known non-change, or null for an action this adapter does not know. */
function mapActions(actions: unknown): Action | 'skip' | null {
  if (!Array.isArray(actions)) return null
  const a = actions.join(',')
  if (a === 'create') return 'create'
  if (a === 'update') return 'update'
  if (a === 'delete') return 'delete'
  if (a === 'delete,create' || a === 'create,delete') return 'replace'
  if (actions.length === 1 && KNOWN_SKIPPED.has(a)) return 'skip'
  return null // e.g. create,forget or anything newer
}

export type TerraformParse = { changes: RawChange[]; unrecognized: number; warnings: string[] }

/**
 * The changes plus the number of managed entries whose actions are unknown, and plan
 * warnings from `errored`/`complete`. A plan of a configuration with no resources has
 * no `resource_changes` key; with a string `format_version` that is an empty list.
 */
export function parseTerraformPlanDetailed(json: unknown): TerraformParse {
  let rcs = isRec(json) ? json.resource_changes : undefined
  if (rcs === undefined && isRec(json) && typeof json.format_version === 'string') rcs = []
  if (!Array.isArray(rcs)) throw new Error('not a terraform plan')
  const rec = json as Rec
  const warnings: string[] = []
  if (rec.errored === true) warnings.push('plan errored')
  if (rec.complete === false) warnings.push('plan incomplete')
  const changes: RawChange[] = []
  let unrecognized = 0
  for (const rc of rcs) {
    if (!isRec(rc) || rc.mode === 'data') continue
    const change = isRec(rc.change) ? rc.change : {}
    const action = mapActions(change.actions)
    if (action === 'skip') continue
    if (action === null) {
      unrecognized++
      continue
    }
    if (typeof rc.address !== 'string' || typeof rc.type !== 'string') continue
    const item: RawChange = { source: 'terraform', address: rc.address, type: rc.type, action }
    // Terraform puts action_reason on the resource_change entry (older docs show it under change).
    const reason = rc.action_reason ?? change.action_reason
    if (action === 'replace' && typeof reason === 'string') item.hint = reason
    changes.push(item)
  }
  return { changes, unrecognized, warnings }
}

export function parseTerraformPlan(json: unknown): RawChange[] {
  return parseTerraformPlanDetailed(json).changes
}
