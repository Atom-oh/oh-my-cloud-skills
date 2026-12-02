import { expect, test, describe } from 'claude-code/testing'
import { assessRisk, isStateful, STATEFUL_TYPES } from '../hooks/lib/risk.ts'
import type { RawChange } from '../hooks/lib/model.ts'

function raw(over: Partial<RawChange> & Pick<RawChange, 'type' | 'action'>): RawChange {
  return { source: 'terraform', address: `${over.type}.x`, ...over }
}

describe('assessRisk', () => {
  test('stateful delete is high and names the type', () => {
    const r = assessRisk(raw({ type: 'aws_db_instance', action: 'delete' }))
    expect(r.risk).toBe('high')
    expect(r.reasons).toEqual(['stateful resource aws_db_instance is deleted'])
  })

  test('IAM delete is high', () => {
    const r = assessRisk(raw({ type: 'aws_iam_role', action: 'delete' }))
    expect(r.risk).toBe('high')
    expect(r.reasons[0]).toContain('aws_iam_role')
  })

  test('CloudFormation IAM delete is high', () => {
    expect(assessRisk(raw({ source: 'cloudformation', type: 'AWS::IAM::Role', action: 'delete' })).risk).toBe('high')
  })

  test('other delete is medium, including unknown types', () => {
    expect(assessRisk(raw({ type: 'aws_instance', action: 'delete' })).risk).toBe('medium')
    const r = assessRisk(raw({ type: 'weird_thing', action: 'delete' }))
    expect(r.risk).toBe('medium')
    expect(r.reasons[0]).toContain('weird_thing')
  })

  test('CloudFormation replace is high for any type', () => {
    const t = assessRisk(raw({ source: 'cloudformation', type: 'AWS::DynamoDB::Table', action: 'replace' }))
    expect(t.risk).toBe('high')
    expect(t.reasons[0]).toContain('AWS::DynamoDB::Table')
    expect(assessRisk(raw({ source: 'cloudformation', type: 'AWS::EC2::Instance', action: 'replace' })).risk).toBe('high')
  })

  test('Terraform replace is high only for stateful types', () => {
    expect(assessRisk(raw({ type: 'aws_db_instance', action: 'replace' })).risk).toBe('high')
    const r = assessRisk(raw({ type: 'aws_instance', action: 'replace' }))
    expect(r.risk).toBe('medium')
    expect(r.reasons[0]).toContain('aws_instance')
  })

  test('replace? is medium, even for stateful types', () => {
    const cf = { source: 'cloudformation' as const, action: 'replace?' as const }
    expect(assessRisk(raw({ ...cf, type: 'AWS::EC2::Instance' })).risk).toBe('medium')
    const s = assessRisk(raw({ ...cf, type: 'AWS::S3::Bucket' }))
    expect(s.risk).toBe('medium')
    expect(s.reasons[0]).toContain('AWS::S3::Bucket')
  })

  test('a nested stack is at least medium for any action but create', () => {
    const stack = { source: 'cloudformation' as const, type: 'AWS::CloudFormation::Stack' }
    const nested = 'nested stack: its changes are not in this file'
    expect(assessRisk(raw({ ...stack, action: 'update' }))).toEqual({ risk: 'medium', reasons: [nested] })
    expect(assessRisk(raw({ ...stack, action: 'replace?' }))).toEqual({
      risk: 'medium',
      reasons: [nested, 'AWS::CloudFormation::Stack may be replaced (Replacement: Conditional)'],
    })
    expect(assessRisk(raw({ ...stack, action: 'delete' }))).toEqual({ risk: 'medium', reasons: [nested, 'AWS::CloudFormation::Stack is deleted'] })
    expect(assessRisk(raw({ ...stack, action: 'replace' })).risk).toBe('high')
    expect(assessRisk(raw({ ...stack, action: 'create' }))).toEqual({ risk: 'low', reasons: [] })
  })

  test('create and update are low', () => {
    for (const action of ['create', 'update'] as const) {
      const r = assessRisk(raw({ type: 'aws_db_instance', action }))
      expect(r.risk).toBe('low')
      expect(r.reasons).toEqual([])
    }
  })
})

describe('isStateful', () => {
  test('recognises Terraform and CloudFormation names', () => {
    expect(isStateful('aws_s3_bucket')).toBe(true)
    expect(isStateful('AWS::DynamoDB::GlobalTable')).toBe(true)
    expect(isStateful('aws_ssm_parameter')).toBe(true)
    expect(STATEFUL_TYPES.size).toBe(27)
  })

  test('rejects stateless and unknown types', () => {
    expect(isStateful('aws_instance')).toBe(false)
    expect(isStateful('AWS::EC2::Instance')).toBe(false)
    expect(isStateful('')).toBe(false)
  })
})
