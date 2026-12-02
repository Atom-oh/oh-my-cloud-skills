// Handwritten `aws cloudformation describe-change-set` output. Shape follows the CLI
// reference (Changes[].ResourceChange). BeforeContext/AfterContext are JSON strings in
// the real output; they carry SECRET-VALUE here so the leak test is meaningful.
export default {
  ChangeSetName: 'demo-cs',
  StackName: 'demo',
  Status: 'CREATE_COMPLETE',
  ExecutionStatus: 'AVAILABLE',
  Changes: [
    { Type: 'Resource', ResourceChange: { Action: 'Add', LogicalResourceId: 'LogsBucket', ResourceType: 'AWS::S3::Bucket', Scope: [], Details: [] } },
    { Type: 'Resource', ResourceChange: { Action: 'Remove', LogicalResourceId: 'OldQueue', ResourceType: 'AWS::SQS::Queue', Scope: [], Details: [] } },
    {
      Type: 'Resource',
      ResourceChange: {
        Action: 'Modify',
        LogicalResourceId: 'WebInstance',
        ResourceType: 'AWS::EC2::Instance',
        Replacement: 'True',
        Scope: ['Properties'],
        Details: [{ Target: { Attribute: 'Properties', Name: 'ImageId', RequiresRecreation: 'Always' }, Evaluation: 'Static', ChangeSource: 'DirectModification' }],
        BeforeContext: '{"Properties":{"UserData":"SECRET-VALUE"}}',
        AfterContext: '{"Properties":{"UserData":"SECRET-VALUE-2"}}',
      },
    },
    {
      Type: 'Resource',
      ResourceChange: {
        Action: 'Modify',
        LogicalResourceId: 'Database',
        ResourceType: 'AWS::RDS::DBInstance',
        Replacement: 'Conditional',
        Scope: ['Properties'],
        Details: [{ Target: { Attribute: 'Properties', Name: 'DBInstanceClass', RequiresRecreation: 'Conditionally' }, Evaluation: 'Dynamic', ChangeSource: 'ParameterReference' }],
      },
    },
    { Type: 'Resource', ResourceChange: { Action: 'Modify', LogicalResourceId: 'WebSg', ResourceType: 'AWS::EC2::SecurityGroup', Replacement: 'False', Scope: ['Properties'], Details: [] } },
    { Type: 'Resource', ResourceChange: { Action: 'Modify', LogicalResourceId: 'Fn', ResourceType: 'AWS::Lambda::Function', Scope: ['Tags'], Details: [] } },
    { Type: 'Resource', ResourceChange: { Action: 'Dynamic', LogicalResourceId: 'Dyn', ResourceType: 'AWS::CloudFormation::CustomResource', Scope: [], Details: [] } },
    { Type: 'Resource', ResourceChange: { Action: 'Import', LogicalResourceId: 'Imported', ResourceType: 'AWS::DynamoDB::Table', Scope: [], Details: [] } },
    { Type: 'Resource', ResourceChange: { Action: 'Frobnicate', LogicalResourceId: 'Odd', ResourceType: 'AWS::S3::Bucket' } },
    { Type: 'Hook', ResourceChange: { Action: 'Add', LogicalResourceId: 'SomeHook', ResourceType: 'AWS::Hook::Thing' } },
    { Type: 'Resource' },
    { Type: 'Resource', ResourceChange: { Action: 'Add', LogicalResourceId: 7, ResourceType: 'AWS::S3::Bucket' } },
    'junk',
  ],
}
