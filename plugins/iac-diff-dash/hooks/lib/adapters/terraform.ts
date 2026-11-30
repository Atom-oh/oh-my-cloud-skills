// Terraform plan adapter: `terraform show -json <plan>` output -> RawChange[].
// Pure function. Copies only address, type, action and the replace reason; never any
// before/after value, which may hold secrets.
import type { Action, RawChange } from '../model.ts'

type Rec = Record<string, unknown>

function isRec(v: unknown): v is Rec {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function mapActions(actions: unknown): Action | null {
  if (!Array.isArray(actions)) return null
  const a = actions.join(',')
  if (a === 'create') return 'create'
  if (a === 'update') return 'update'
  if (a === 'delete') return 'delete'
  if (a === 'delete,create' || a === 'create,delete') return 'replace'
  return null // no-op, read, forget and anything unknown
}

export function parseTerraformPlan(json: unknown): RawChange[] {
  const rcs = isRec(json) ? json.resource_changes : undefined
  if (!Array.isArray(rcs)) throw new Error('not a terraform plan')
  const out: RawChange[] = []
  for (const rc of rcs) {
    if (!isRec(rc) || rc.mode === 'data') continue
    const change = isRec(rc.change) ? rc.change : {}
    const action = mapActions(change.actions)
    if (!action || typeof rc.address !== 'string' || typeof rc.type !== 'string') continue
    const item: RawChange = { source: 'terraform', address: rc.address, type: rc.type, action }
    // Terraform puts action_reason on the resource_change entry (older docs show it under change).
    const reason = rc.action_reason ?? change.action_reason
    if (action === 'replace' && typeof reason === 'string') item.hint = reason
    out.push(item)
  }
  return out
}
