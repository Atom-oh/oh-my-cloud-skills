import { expect, test, describe } from 'claude-code/testing'
import { parseTerraformPlan, parseTerraformPlanDetailed } from '../hooks/lib/adapters/terraform.ts'
import real from './fixtures/terraform-real.ts'
import aws from './fixtures/terraform-aws.ts'
import empty from './fixtures/terraform-empty.ts'

describe('parseTerraformPlan (real terraform_data plan)', () => {
  const out = parseTerraformPlan(real)
  const byAddr = Object.fromEntries(out.map((c) => [c.address, c]))

  test('maps create, update, delete and replace; omits no-op', () => {
    expect(byAddr['terraform_data.new']?.action).toBe('create')
    expect(byAddr['terraform_data.upd']?.action).toBe('update')
    expect(byAddr['terraform_data.del']?.action).toBe('delete')
    expect(byAddr['terraform_data.rep']?.action).toBe('replace')
    expect(byAddr['terraform_data.keep']).toBeUndefined()
    expect(out.length).toBe(4)
  })

  test('sets source and type; hint only on the replaced resource', () => {
    expect(byAddr['terraform_data.rep']).toEqual({
      source: 'terraform',
      address: 'terraform_data.rep',
      type: 'terraform_data',
      action: 'replace',
      hint: 'replace_because_cannot_update',
    })
    // The real plan also gives `del` an action_reason; it must not become a hint.
    expect(byAddr['terraform_data.del']).not.toHaveProperty('hint')
    expect(byAddr['terraform_data.new']).not.toHaveProperty('hint')
  })
})

describe('parseTerraformPlan (handwritten AWS plan)', () => {
  const out = parseTerraformPlan(aws)
  const byAddr = Object.fromEntries(out.map((c) => [c.address, c]))

  test('delete, replace (both orders), create, update', () => {
    expect(byAddr['aws_db_instance.main']?.action).toBe('delete')
    expect(byAddr['aws_instance.web']?.action).toBe('replace')
    expect(byAddr['aws_lambda_function.cbd']?.action).toBe('replace')
    expect(byAddr['aws_s3_bucket.logs']?.action).toBe('create')
    expect(byAddr['aws_security_group.web']?.action).toBe('update')
  })

  test('replace hint equals action_reason; absent otherwise', () => {
    expect(byAddr['aws_instance.web']?.hint).toBe('replace_because_cannot_update')
    expect(byAddr['aws_lambda_function.cbd']?.hint).toBe('replace_because_tainted')
    expect(byAddr['aws_db_instance.main']).not.toHaveProperty('hint')
  })

  test('omits data sources, read, no-op, moved and forget', () => {
    expect(out.map((c) => c.address).sort()).toEqual([
      'aws_db_instance.main',
      'aws_instance.web',
      'aws_lambda_function.cbd',
      'aws_s3_bucket.logs',
      'aws_security_group.web',
    ])
  })

  test('forget is not counted as delete or replace', () => {
    expect(byAddr['aws_dynamodb_table.orphan']).toBeUndefined()
  })

  test('no before/after value leaks into the output', () => {
    expect(JSON.stringify(out)).not.toContain('SECRET-VALUE')
  })

  test('RawChange carries only source, address, type, action and hint', () => {
    for (const c of out) {
      expect(Object.keys(c).every((k) => ['source', 'address', 'type', 'action', 'hint'].includes(k))).toBe(true)
    }
  })
})

describe('parseTerraformPlan errors', () => {
  test('throws when resource_changes is not an array', () => {
    expect(() => parseTerraformPlan({})).toThrow('not a terraform plan')
    expect(() => parseTerraformPlan({ resource_changes: 'x' })).toThrow('not a terraform plan')
    expect(() => parseTerraformPlan(null)).toThrow('not a terraform plan')
    expect(() => parseTerraformPlan('plan')).toThrow('not a terraform plan')
  })

  test('empty resource_changes yields no changes', () => {
    expect(parseTerraformPlan({ resource_changes: [] })).toEqual([])
  })
})

describe('parseTerraformPlanDetailed', () => {
  const one = (actions: unknown, extra: Record<string, unknown> = {}) => ({
    format_version: '1.2',
    resource_changes: [{ address: 'x.y', type: 'x', mode: 'managed', change: { actions }, ...extra }],
  })

  test('the existing signature returns the same changes', () => {
    expect(parseTerraformPlanDetailed(real).changes).toEqual(parseTerraformPlan(real))
    expect(parseTerraformPlanDetailed(aws).changes).toEqual(parseTerraformPlan(aws))
  })

  test('no-op, read, forget and data sources are known: not counted as unrecognized', () => {
    expect(parseTerraformPlanDetailed(aws).unrecognized).toBe(0)
    expect(parseTerraformPlanDetailed(real).unrecognized).toBe(0)
    for (const a of [['no-op'], ['read'], ['forget']]) expect(parseTerraformPlanDetailed(one(a)).unrecognized).toBe(0)
    expect(parseTerraformPlanDetailed(one(['bogus'], { mode: 'data' })).unrecognized).toBe(0)
  })

  test('unknown action arrays are counted, not silently dropped', () => {
    for (const a of [['create', 'forget'], ['bogus'], [], 'delete', undefined]) {
      const d = parseTerraformPlanDetailed(one(a))
      expect(d.changes).toEqual([])
      expect(d.unrecognized).toBe(1)
    }
  })

  test('a real empty plan (no resource_changes key) is an empty list', () => {
    expect(parseTerraformPlanDetailed(empty)).toEqual({ changes: [], unrecognized: 0, warnings: [] })
    expect(parseTerraformPlan(empty)).toEqual([])
  })

  test('errored: true and complete: false add warnings; absent or non-boolean keys add none', () => {
    expect(parseTerraformPlanDetailed({ ...empty, errored: true }).warnings).toEqual(['plan errored'])
    expect(parseTerraformPlanDetailed({ ...empty, complete: false }).warnings).toEqual(['plan incomplete'])
    expect(parseTerraformPlanDetailed({ ...empty, errored: true, complete: false }).warnings).toEqual(['plan errored', 'plan incomplete'])
    expect(parseTerraformPlanDetailed(aws).warnings).toEqual([])
    expect(parseTerraformPlanDetailed({ ...empty, errored: 'yes', complete: 0 }).warnings).toEqual([])
  })

  test('still throws for JSON that is not a plan', () => {
    expect(() => parseTerraformPlanDetailed({})).toThrow('not a terraform plan')
    expect(() => parseTerraformPlanDetailed({ format_version: '1.2', resource_changes: 'x' })).toThrow('not a terraform plan')
  })
})
