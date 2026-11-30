import { expect, test, describe } from 'claude-code/testing'
import {
  buildPlan,
  detectFormat,
  observedPlanFile,
  summaryLine,
  toastText,
  type Plan,
} from '../hooks/lib/model.ts'
import real from './fixtures/terraform-real.ts'
import aws from './fixtures/terraform-aws.ts'
import changeset from './fixtures/changeset.ts'

function tfPlan(entries: Array<{ type: string; actions: string[]; reason?: string }>) {
  return {
    resource_changes: entries.map((e, i) => ({
      address: `${e.type}.r${i}`,
      type: e.type,
      change: { actions: e.actions },
      ...(e.reason ? { action_reason: e.reason } : {}),
    })),
  }
}

function plan(counts: Partial<Plan['counts']>): Plan {
  return {
    source: 'terraform',
    changes: [],
    counts: { create: 0, update: 0, delete: 0, replace: 0, 'replace?': 0, ...counts },
  }
}

const RANK = ['high', 'medium', 'low']

describe('detectFormat', () => {
  test('recognizes terraform and cloudformation, rejects the rest', () => {
    expect(detectFormat({ resource_changes: [] })).toBe('terraform')
    expect(detectFormat({ Changes: [] })).toBe('cloudformation')
    expect(detectFormat({})).toBeNull()
    expect(detectFormat([])).toBeNull()
    expect(detectFormat(null)).toBeNull()
    expect(detectFormat('plan')).toBeNull()
    expect(detectFormat({ resource_changes: {} })).toBeNull()
  })
})

describe('buildPlan', () => {
  test('empty and all-no-op plans have no changes', () => {
    for (const json of [{ resource_changes: [] }, tfPlan([{ type: 'aws_s3_bucket', actions: ['no-op'] }]), { Changes: [] }]) {
      const p = buildPlan(json)
      expect(p.changes).toEqual([])
      expect(p.counts).toEqual({ create: 0, update: 0, delete: 0, replace: 0, 'replace?': 0 })
      expect(summaryLine(p)).toBe('iac: no changes')
      expect(toastText(p)).toBeNull()
    }
  })

  test('non-plan JSON throws unrecognized plan format', () => {
    for (const json of [{}, [], null, 'text', 42, undefined]) {
      expect(() => buildPlan(json)).toThrow('unrecognized plan format')
    }
  })

  test('orders high before medium before low, stable inside a band', () => {
    const p = buildPlan(
      tfPlan([
        { type: 'aws_s3_bucket', actions: ['create'] },
        { type: 'aws_db_instance', actions: ['delete'] },
        { type: 'aws_s3_bucket', actions: ['create'] },
        { type: 'aws_sqs_queue', actions: ['delete'] },
        { type: 'aws_db_instance', actions: ['delete', 'create'] },
        { type: 'aws_sqs_queue', actions: ['delete'] },
      ]),
    )
    const meds = p.changes.filter((c) => c.risk === 'medium').map((c) => c.address)
    expect(meds).toEqual(['aws_sqs_queue.r3', 'aws_sqs_queue.r5'])
    expect(p.changes.map((c) => c.risk)).toEqual(['high', 'high', 'medium', 'medium', 'low', 'low'])
    const ranks = p.changes.map((c) => RANK.indexOf(c.risk))
    expect(ranks).toEqual([...ranks].sort((a, b) => a - b))
    expect(p.changes[0].risk).toBe('high')
    const highs = p.changes.filter((c) => c.risk === 'high').map((c) => c.address)
    expect(highs).toEqual(['aws_db_instance.r1', 'aws_db_instance.r4'])
    const lows = p.changes.filter((c) => c.risk === 'low').map((c) => c.address)
    expect(lows).toEqual(['aws_s3_bucket.r0', 'aws_s3_bucket.r2'])
  })

  test('600 changes: counts are exact', () => {
    const entries = Array.from({ length: 600 }, (_, i) => ({
      type: i % 3 === 0 ? 'aws_db_instance' : 'aws_s3_bucket',
      actions: i % 2 === 0 ? ['create'] : ['delete'],
    }))
    const p = buildPlan(tfPlan(entries))
    expect(p.changes).toHaveLength(600)
    expect(Object.values(p.counts).reduce((a, b) => a + b, 0)).toBe(600)
    expect(p.counts.create).toBe(300)
    expect(p.counts.delete).toBe(300)
  })
})

describe('real fixtures through buildPlan', () => {
  test('terraform real plan: replace first with the hint in reasons', () => {
    const p = buildPlan(real)
    expect(p.source).toBe('terraform')
    const ranks = p.changes.map((c) => RANK.indexOf(c.risk))
    expect(ranks).toEqual([...ranks].sort((a, b) => a - b))
    const replace = p.changes.find((c) => c.action === 'replace')
    expect(replace).toBeDefined()
    expect(replace!.reasons.some((r) => r.includes('replace_because_cannot_update'))).toBe(true)
    expect(replace!.reasons).toEqual(['terraform_data is replaced', 'replace_because_cannot_update'])
    // terraform_data is not stateful: no high change, so a medium one (delete) leads.
    expect(p.changes[0].risk).toBe('medium')
    expect(summaryLine(p)).toBe('iac: 1 replace, 1 delete, 1 update, 1 create')
  })

  test('terraform aws fixture', () => {
    const p = buildPlan(aws)
    expect(p.changes[0].risk).toBe('high')
    const ranks = p.changes.map((c) => RANK.indexOf(c.risk))
    expect(ranks).toEqual([...ranks].sort((a, b) => a - b))
    expect(summaryLine(p)).toBe('iac: 2 replace, 1 delete, 1 update, 1 create')
  })

  test('cloudformation change set', () => {
    const p = buildPlan(changeset)
    expect(p.source).toBe('cloudformation')
    expect(p.changes[0].risk).toBe('high')
    const ranks = p.changes.map((c) => RANK.indexOf(c.risk))
    expect(ranks).toEqual([...ranks].sort((a, b) => a - b))
    expect(summaryLine(p)).toBe('iac: 1 replace, 2 replace?, 1 delete, 3 update, 1 create')
  })
})

describe('summaryLine and toastText', () => {
  test('order replace, replace?, delete, update, create; zeros omitted', () => {
    expect(summaryLine(plan({ create: 14, delete: 1, replace: 2 }))).toBe('iac: 2 replace, 1 delete, 14 create')
    expect(summaryLine(plan({ create: 1, update: 2, 'replace?': 3, delete: 4, replace: 5 }))).toBe(
      'iac: 5 replace, 3 replace?, 4 delete, 2 update, 1 create',
    )
    expect(summaryLine(plan({}))).toBe('iac: no changes')
  })

  test('toast only for delete/replace/replace?', () => {
    expect(toastText(plan({ create: 5, update: 2 }))).toBeNull()
    expect(toastText(plan({ replace: 2, delete: 1, create: 14 }))).toBe('iac: 2 replace, 1 delete — review before apply')
    expect(toastText(plan({ delete: 1 }))).toBe('iac: 1 delete — review before apply')
    expect(toastText(plan({ 'replace?': 1 }))).toBe('iac: 1 replace? — review before apply')
  })
})

describe('observedPlanFile', () => {
  const tf = (file: string) => ({ file, kind: 'terraform-plan' })
  const cs = (file: string) => ({ file, kind: 'changeset-json' })

  test('terraform plan -out forms', () => {
    expect(observedPlanFile('terraform plan -out=tfplan')).toEqual(tf('tfplan'))
    expect(observedPlanFile('terraform plan -out tfplan')).toEqual(tf('tfplan'))
    expect(observedPlanFile('terraform plan -var x=1 -out=/work/p.bin -lock=false')).toEqual(tf('/work/p.bin'))
    expect(observedPlanFile('terraform -chdir=infra plan -out=tfplan')).toEqual({ ...tf('tfplan'), dir: 'infra' })
    expect(observedPlanFile('cd infra && terraform plan -out=tfplan')).toEqual({ ...tf('tfplan'), dir: 'infra' })
    expect(observedPlanFile('terraform plan -out="my plan.bin"')).toEqual(tf('my plan.bin'))
    expect(observedPlanFile("terraform plan -out 'my plan.bin' | tee log")).toEqual(tf('my plan.bin'))
    expect(observedPlanFile('terraform plan -out=tfplan && terraform show -json tfplan')).toEqual(tf('tfplan'))
  })

  test('cloudformation describe-change-set redirected to a file', () => {
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s --change-set-name c > cs.json')).toEqual(cs('cs.json'))
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s >cs.json')).toEqual(cs('cs.json'))
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s > "my cs.json" 2>&1')).toEqual(cs('my cs.json'))
    expect(observedPlanFile("aws cloudformation describe-change-set --stack-name s > '/w/cs.json'")).toEqual(cs('/w/cs.json'))
  })

  test('dir carries -chdir and cd context; absent otherwise', () => {
    expect(observedPlanFile('terraform plan -out=p')).toEqual(tf('p'))
    expect('dir' in observedPlanFile('terraform plan -out=p')!).toBe(false)
    expect(observedPlanFile('terraform -chdir="my infra" plan -out=p')).toEqual({ ...tf('p'), dir: 'my infra' })
    expect(observedPlanFile("cd '/w/my infra' && terraform plan -out=p")).toEqual({ ...tf('p'), dir: '/w/my infra' })
    expect(observedPlanFile('cd /w; terraform -chdir=infra plan -out=p')).toEqual({ ...tf('p'), dir: '/w/infra' })
    expect(observedPlanFile('cd /w && terraform -chdir=/abs plan -out=p')).toEqual({ ...tf('p'), dir: '/abs' })
    expect(observedPlanFile('cd out && aws cloudformation describe-change-set --stack-name s > cs.json')).toEqual({
      ...cs('cs.json'),
      dir: 'out',
    })
    expect(observedPlanFile('terraform plan -out=p && cd later')).toEqual(tf('p'))
    expect(observedPlanFile('terraform -chdir=$INFRA plan -out=p')).toBeNull()
    expect(observedPlanFile('terraform -chdir=~/infra plan -out=p')).toBeNull()
    expect(observedPlanFile('cd $INFRA && terraform plan -out=p')).toBeNull()
    expect(observedPlanFile('cd ~/infra && terraform plan -out=p')).toBeNull()
    expect(observedPlanFile('cd $INFRA && aws cloudformation describe-change-set --stack-name s > cs.json')).toBeNull()
  })

  test('paths that would parse as a flag or a device are null', () => {
    expect(observedPlanFile('terraform plan -out=-foo')).toBeNull()
    expect(observedPlanFile('terraform plan -out -foo')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s > -x')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s > /dev/null')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s > /dev/stdout')).toBeNull()
    expect(observedPlanFile('terraform plan -out=/dev/null')).toBeNull()
  })

  test('shell syntax around the path never leaks into it', () => {
    expect(observedPlanFile('terraform plan -out=x\\ y')).toBeNull()
    expect(observedPlanFile('(terraform plan -out=p)')).toEqual(tf('p'))
    expect(observedPlanFile('terraform plan -out=p)')).toEqual(tf('p'))
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s --query "a > b"')).toBeNull()
    expect(observedPlanFile("aws cloudformation describe-change-set --query 'a > b' > cs.json")).toEqual(cs('cs.json'))
    expect(observedPlanFile('terraform plan > -out=x')).toBeNull()
    expect(observedPlanFile('terraform plan -out=a -out=b')).toEqual(tf('b'))
    expect(observedPlanFile('terraform plan -var "x=a; b" -out=p')).toEqual(tf('p'))
  })

  test('unexpanded paths and non-matching commands are null', () => {
    expect(observedPlanFile('terraform plan -out=$PLAN')).toBeNull()
    expect(observedPlanFile('terraform plan -out=~/p')).toBeNull()
    expect(observedPlanFile('terraform plan -out ~/p')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s > $OUT')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s > ~/cs.json')).toBeNull()
    expect(observedPlanFile('terraform plan')).toBeNull()
    expect(observedPlanFile('terraform apply -out=x')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s >> cs.json')).toBeNull()
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s 2> err.txt')).toBeNull()
    expect(observedPlanFile('')).toBeNull()
  })

  test('a mention inside another word or argument does not count', () => {
    expect(observedPlanFile('echo terraform plan -out=x')).toBeNull()
    expect(observedPlanFile('echo "terraform plan -out=x"')).toBeNull()
    expect(observedPlanFile('grep terraform plan -out=x')).toBeNull()
    expect(observedPlanFile('myterraform plan -out=x')).toBeNull()
    expect(observedPlanFile('terraform planx -out=x')).toBeNull()
    expect(observedPlanFile('terraform plan && echo -out=x')).toBeNull()
    expect(observedPlanFile('echo aws cloudformation describe-change-set > x.json')).toBeNull()
  })
})
