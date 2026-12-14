---
title: "대화에서 보는 IaC 변경"
---

# 대화에서 보는 IaC 변경

plan의 변경을 텍스트로 보고 싶을 때 읽기 전용 `iac-diff-status` 스킬을 사용합니다.
저장한 Terraform plan, `terraform show -json` 파일, CloudFormation/CDK 변경 세트 JSON
파일 중 하나의 경로를 준비합니다.

## 보고서 한 번 읽기 {#read}

1. `iac-diff-dash:iac-diff-status`를 고르고 파일을 지정합니다. 바이너리 Terraform
   plan이라면 plan을 만든 디렉터리도 알려 줍니다.
2. 스킬은 값을 출력하지 않는 필터로 파일을 읽습니다. 변경마다 작업, 유형, 주소를 한
   줄씩 출력하며 변경 전후 값은 출력하지 않습니다.
3. 보고서를 읽습니다. 요약 줄, 경고, 위험도 높은 변경, 중간 변경, 낮은 변경의 개수
   순서로 나옵니다.

## 위험도 해석 {#interpret}

위험도 높음은 상태를 가진 리소스가 삭제되거나 교체되는 경우, IAM 리소스가 삭제되는
경우, CloudFormation이 리소스를 교체하는 경우입니다. 중첩 스택 행은 생성이 아니면 최소
중간입니다. 중첩 스택 자체의 변경은 이 파일에 없기 때문입니다. 경고는 오류가 났거나
완료되지 않은 plan, 페이지가 더 있는 변경 세트, 스킬이 모르는 작업을 표시합니다.
보고서는 참고용이며 plan을 승인하지 않습니다.

## 보고서가 실패할 때 {#lookup}

파일이 plan이나 변경 세트가 아니거나, 변경 세트가 준비되지 않았거나, `terraform show`가
실패하면 스킬은 파일을 출력하지 않고 멈춥니다. plan이나 변경 세트를 대신 만들지
않습니다. Claude Code 패널에서 plan을 보려면 [대시보드 가이드](/docs/iac-diff-dash/overview#how-it-runs)를
따릅니다.
