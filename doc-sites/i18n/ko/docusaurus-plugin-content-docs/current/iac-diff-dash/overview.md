---
sidebar_position: 0
title: "iac-diff-dash 개요"
---
# iac-diff-dash

Claude에게 묻지 않고도 Terraform plan이나 CloudFormation/CDK 변경 세트가 무엇을
바꾸는지 삭제 위험 순으로 확인합니다. Claude Code에서 `iac-diff-dash`는 모드(mod)로
동작하며 패널, 프롬프트 아래 상태 줄, 토스트 알림을 표시합니다. Codex처럼 화면을 그릴
수 없는 곳에서는 `iac-diff-status` 스킬이 같은 내용을 텍스트로 보고합니다.

## 표시하는 내용 {#what-it-shows}

패널에는 변경 요약, 불러온 파일 이름과 불러온 시각, plan 종류, 경고가 나오고, 그
다음에 위험도 높음·중간인 변경이 나타납니다. 상태를 가진 리소스 유형의 삭제나 교체,
IAM 삭제, CloudFormation 교체는 위험도 높음입니다. 중첩 스택의 변경은 생성이 아니면
최소 중간입니다. 중첩 스택 자체의 변경은 별도 변경 세트에 있기 때문입니다. 나중에
불러오기가 실패하면 이전 plan을 그대로 두고 빨간색 `previous plan kept` 줄을 표시합니다.

## 작동 방식 {#how-it-runs}

저장한 plan이나 변경 세트는 `/iac-diff <file>`로 불러오고, 마지막 파일을 다시 불러오려면
`/iac-diff`, 패널과 상태 줄을 지우려면 `/iac-diff stop`을 실행합니다.
`terraform plan -out=<file>`을 실행했거나 `aws cloudformation describe-change-set`
출력을 파일로 저장한 Bash 호출이 성공하면, 모드가 그 파일을 스스로 불러옵니다. 이
감시 기능은 명령 텍스트만 읽고 안전하게 읽을 수 없는 명령은 건너뜁니다. 그럴 때는
`/iac-diff <file>`을 실행합니다.

Terraform plan 파일은 바이너리이므로 모드가 `terraform show -json <file>`을 실행해
읽습니다. JSON 파일은 그대로 읽습니다. `r`을 누르면 파일을 다시 불러옵니다. plan에
위험도 높은 변경이 있으면 `v`가 Claude에게 그 변경을 검토하고 적용해도 안전한지
알려 달라고 요청합니다. Esc는 패널을 닫습니다.

## 제한 사항 {#limits}

iac-diff-dash는 읽기 전용입니다. 실행하는 프로세스는 `terraform show -json` 하나뿐이며,
이미 JSON인 파일에는 실행하지 않습니다. `plan`, `apply`, 배포를 실행하지 않고, AWS API를
호출하지 않으며, 도구 호출을 승인하거나 거부하지 않습니다. 검토 버튼은 개수와 파일
위치만 담은 프롬프트를 Claude에게 넘기며, plan 텍스트나 값은 넣지 않습니다. plan
적용은 여전히 사람이나 CI가 결정합니다.

`terraform show`는 작업 디렉터리의 `.terraform` 아래 공급자 플러그인을 실행하므로,
신뢰하는 디렉터리에서 만든 plan에만 사용합니다. 변경 전후 값은 보관하지 않습니다.
패널은 Claude Code 터미널과 데스크톱 앱에서 그려지고, 그 밖의 곳에서는 `/iac-diff`가
한 줄 요약을 돌려줍니다. 모드는 사용자 권한으로 Claude Code 안에서 실행되는 코드입니다.
`claude plugin validate`로 동작을 확인할 수 있고 `--safe-mode`로 끌 수 있습니다.

## 시작하기 {#get-started}

[호스트에 iac-diff-dash를 설치하고 첫 결과 확인하기](/docs/iac-diff-dash/installation)

[변경 보고서 읽기](/docs/iac-diff-dash/skills/iac-diff-status)
