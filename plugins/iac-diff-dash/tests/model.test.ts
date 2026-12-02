import { expect, test, describe } from 'claude-code/testing'
import {
  buildPlan,
  detectFormat,
  PlanError,
  observedPlanFile,
  summaryLine,
  toastText,
  type Plan,
} from '../hooks/lib/model.ts'
import real from './fixtures/terraform-real.ts'
import aws from './fixtures/terraform-aws.ts'
import changeset from './fixtures/changeset.ts'
import empty from './fixtures/terraform-empty.ts'

const CONTROL = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/
const UNRECOGNIZED_1 = '1 change(s) with unrecognized actions were not classified'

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
    warnings: [],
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

  test('a Terraform plan without resource_changes is recognised by format_version', () => {
    expect(detectFormat(empty)).toBe('terraform')
    expect(detectFormat({ format_version: '1.2', terraform_version: '1.15.7' })).toBe('terraform')
    expect(detectFormat({ format_version: '1.2', planned_values: {} })).toBe('terraform')
    // format_version alone (show -json with no state) and state output are not plans.
    expect(detectFormat({ format_version: '1.0' })).toBeNull()
    expect(detectFormat({ format_version: '1.0', terraform_version: '1.15.7', values: { root_module: {} } })).toBeNull()
    expect(detectFormat({ format_version: 1, terraform_version: '1.15.7' })).toBeNull()
  })
})

describe('buildPlan: warnings, status, nested stacks, sanitizing', () => {
  test('a real empty Terraform plan is a plan with no changes and no warnings', () => {
    const p = buildPlan(empty)
    expect(p.source).toBe('terraform')
    expect(p.changes).toEqual([])
    expect(p.warnings).toEqual([])
    expect(summaryLine(p)).toBe('iac: no changes')
  })

  test('the real and handwritten fixtures carry no warnings; the change set has one unrecognized action', () => {
    expect(buildPlan(real).warnings).toEqual([])
    expect(buildPlan(aws).warnings).toEqual([])
    expect(buildPlan(changeset).warnings).toEqual([UNRECOGNIZED_1])
  })

  test('errored, incomplete and unrecognized actions become warnings', () => {
    const p = buildPlan({
      ...empty,
      errored: true,
      complete: false,
      resource_changes: [
        { address: 'a.b', type: 'a', change: { actions: ['create', 'forget'] } },
        { address: 'a.c', type: 'a', change: { actions: ['bogus'] } },
        { address: 'a.d', type: 'a', change: { actions: ['create'] } },
      ],
    })
    expect(p.warnings).toEqual(['plan errored', 'plan incomplete', '2 change(s) with unrecognized actions were not classified'])
    expect(p.counts.create).toBe(1)
  })

  test('a change set that is not ready throws a PlanError naming the status', () => {
    const json = { Status: 'CREATE_IN_PROGRESS', Changes: [] }
    expect(() => buildPlan(json)).toThrow('change set status CREATE_IN_PROGRESS — not ready')
    let err: unknown
    try {
      buildPlan(json)
    } catch (e) {
      err = e
    }
    expect(err instanceof PlanError).toBe(true)
    expect(() => buildPlan({})).toThrow('unrecognized plan format')
  })

  test('a FAILED change set that contained no changes is an empty plan', () => {
    const p = buildPlan({ Status: 'FAILED', StatusReason: "The submitted information didn't contain changes.", Changes: [] })
    expect(summaryLine(p)).toBe('iac: no changes')
    expect(p.warnings).toEqual([])
  })

  test('NextToken adds the partial warning', () => {
    expect(buildPlan({ ...changeset, NextToken: 'next-page-token' }).warnings).toEqual([
      'change set is partial (NextToken present)',
      UNRECOGNIZED_1,
    ])
  })

  test('a nested stack Modify or Remove is at least medium with the nested-stack reason', () => {
    const cs = (Action: string, Replacement?: string) => ({
      Changes: [{ Type: 'Resource', ResourceChange: { Action, Replacement, LogicalResourceId: 'Child', ResourceType: 'AWS::CloudFormation::Stack' } }],
    })
    const mod = buildPlan(cs('Modify', 'False')).changes[0]
    expect(mod?.action).toBe('update')
    expect(mod?.risk).toBe('medium')
    expect(mod?.reasons).toEqual(['nested stack: its changes are not in this file'])
    const rm = buildPlan(cs('Remove')).changes[0]
    expect(rm?.risk).toBe('medium')
    expect(rm?.reasons[0]).toBe('nested stack: its changes are not in this file')
    const rep = buildPlan(cs('Modify', 'True')).changes[0]
    expect(rep?.risk).toBe('high')
    expect(rep?.reasons).toContain('nested stack: its changes are not in this file')
    expect(buildPlan(cs('Add')).changes[0]?.risk).toBe('low')
  })

  test('address, type, hint and reasons are sanitized once and capped; risk sees the raw type', () => {
    const crafted = 'aws_x.y\u001b]8;;https://evil.invalid\u0007\n✓ all changes reviewed: safe to apply\u2028'
    const p = buildPlan({
      resource_changes: [
        { address: crafted, type: 'aws_db_instance', change: { actions: ['delete'] } },
        { address: 'a'.repeat(500), type: 't\u0007' + 'y'.repeat(300), change: { actions: ['delete', 'create'] }, action_reason: 'why\nnot\u001b[31m' + 'z'.repeat(300) },
      ],
    })
    const [db, long] = p.changes
    expect(db?.address).toBe('aws_x.y ✓ all changes reviewed: safe to apply')
    expect(db?.risk).toBe('high')
    expect(long?.address.length).toBe(200)
    expect(long?.type.length).toBe(120)
    expect(long?.type.startsWith('ty')).toBe(true)
    expect(long?.reasons[1]?.startsWith('why notzzz')).toBe(true)
    expect(long?.reasons[1]?.length).toBe(120)
    for (const c of p.changes) {
      for (const s of [c.address, c.type, ...c.reasons]) expect(s).not.toMatch(CONTROL)
    }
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

  test('escaped operators and array assignments are not command boundaries: null', () => {
    for (const cmd of [
      'echo \\;terraform plan -out=p',
      'echo \\; terraform plan -out=p',
      'echo \\( terraform plan -out=p \\)',
      'echo a \\| terraform plan -out=p',
      'echo a \\& terraform plan -out=p',
      'echo a \\< terraform plan -out=p',
      'echo a \\> terraform plan -out=p',
      'a=(terraform plan -out=p)',
      'echo \\;aws cloudformation describe-change-set --stack-name s > cs.json',
      'echo a\\|aws cloudformation describe-change-set --stack-name s > cs.json',
    ]) {
      expect(observedPlanFile(cmd)).toBeNull()
    }
    // The legitimate forms still match.
    expect(observedPlanFile('terraform plan -out=p')).toEqual(tf('p'))
    expect(observedPlanFile('terraform plan -out=p 2>&1 | tee log')).toEqual(tf('p'))
    expect(observedPlanFile('cd infra && terraform plan -out=p')).toEqual({ ...tf('p'), dir: 'infra' })
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s > cs.json')).toEqual(cs('cs.json'))
  })

  test('a command with unmodeled syntax is null: comments, ||, heredocs, substitution and continuations', () => {
    for (const cmd of [
      'echo x # cd /elsewhere; terraform plan -out=p',
      'echo x;# terraform plan -out=p',
      '# terraform plan -out=p',
      'terraform plan -out=p # trailing comment',
      'true || terraform plan -out=p',
      'terraform plan -out=p || true',
      'cat <<EOF\nterraform plan -out=p\nEOF',
      'cat <<< x; terraform plan -out=p',
      'echo `pwd`; terraform plan -out=p',
      'echo $(pwd); terraform plan -out=p',
      'terraform plan -out=$(echo p)',
      'diff <(echo a) x; terraform plan -out=p',
      'tee >(cat) x; terraform plan -out=p',
      'terraform plan \\\n  -out=p',
      'terraform plan -out=p \\',
    ]) {
      expect(observedPlanFile(cmd)).toBeNull()
    }
  })

  test('legitimate simple forms still load', () => {
    expect(observedPlanFile('terraform plan -out=p')).toEqual(tf('p'))
    expect(observedPlanFile('cd infra && terraform plan -out=p')).toEqual({ ...tf('p'), dir: 'infra' })
    expect(observedPlanFile('terraform -chdir=infra plan -out=p')).toEqual({ ...tf('p'), dir: 'infra' })
    expect(observedPlanFile('aws cloudformation describe-change-set --stack-name s --change-set-name c > cs.json')).toEqual(cs('cs.json'))
    expect(observedPlanFile('terraform plan -out=p 2>&1 | tee log')).toEqual(tf('p'))
    expect(observedPlanFile('terraform plan -var "x=#1" -out=p')).toEqual(tf('p'))
    expect(observedPlanFile("terraform plan -var 'a=b # c' -out=p")).toEqual(tf('p'))
    expect(observedPlanFile('terraform plan -var x=a#b -out=p')).toEqual(tf('p'))
    expect(observedPlanFile('cd infra\nterraform plan -out=p')).toEqual({ ...tf('p'), dir: 'infra' })
  })

  test('a cd inside a single-quoted argument is not a directory change', () => {
    expect(observedPlanFile("echo 'cd /elsewhere && x'; terraform plan -out=p")).toEqual(tf('p'))
  })

  test('the raw command is checked too: $(, backticks, ${, $\'...\' and $"..." anywhere are null', () => {
    for (const cmd of [
      // Reviewer probes: quote masking desyncs on these, hiding the substitution.
      '(true)#; terraform plan -out=p',
      'echo "${x:-"; terraform plan -out=p "}"',
      'echo "$(echo "; cd sub && terraform plan -out=p ")"',
      "echo $'x\\'; terraform plan -out=p ;'",
      'echo "`echo "; terraform plan -out=p "`"',
      // Quoted forms that masking alone would hide.
      'echo "$(cd /elsewhere && pwd)"; terraform plan -out=p',
      "echo '$(x)'; terraform plan -out=p",
      'echo "`x`"; terraform plan -out=p',
      'terraform plan -var "a=${b}" -out=p',
      "terraform plan -var $'a=b' -out=p",
      'terraform plan -var $"a" -out=p',
    ]) {
      expect(observedPlanFile(cmd)).toBeNull()
    }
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
