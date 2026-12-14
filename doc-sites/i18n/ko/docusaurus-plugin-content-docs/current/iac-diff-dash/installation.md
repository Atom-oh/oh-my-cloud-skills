---
title: "iac-diff-dash 설치"
---

# iac-diff-dash 설치

실제 결과를 보려면 저장한 Terraform plan(`terraform plan -out=tfplan`)이나 JSON으로
저장한 변경 세트(`aws cloudformation describe-change-set … --output json > changeset.json`)가
필요합니다. Terraform plan이라면 plan을 만든 디렉터리에 `.terraform` 폴더가 있어야
합니다. `terraform show`가 그곳에서 공급자 스키마를 읽기 때문입니다.

## Claude Code {#claude-code}

Claude Code 안에서 다음 명령을 실행한 뒤 새 세션을 시작합니다.

```text
/plugin marketplace add Atom-oh/oh-my-cloud-skills
/plugin install iac-diff-dash@oh-my-cloud-skills
```

plan을 만든 디렉터리에서 세션을 시작하고 `/iac-diff tfplan`을 실행합니다. 패널에
기대한 파일 이름과 불러온 시각이 나오는지 확인합니다. 다시 불러오려면 `r`을 누릅니다.

## Codex {#codex}

터미널에서 마켓플레이스를 추가합니다.

```bash
codex plugin marketplace add Atom-oh/oh-my-cloud-skills
```

Codex에서 `/plugins`를 열어 `iac-diff-dash`를 설치하고 새 스레드를 시작합니다. 스킬
선택기에서 `iac-diff-dash:iac-diff-status`를 고르고 plan 또는 변경 세트 파일을 지정합니다.

## 첫 결과 확인 {#first-result}

"Failed to load plugin schemas"로 불러오기가 실패하면 `.terraform`이 있는 디렉터리에서
명령을 실행하거나 그 아래의 상대 경로를 지정합니다. 준비되지 않은 변경 세트는 빈 plan
대신 상태를 표시합니다. `CREATE_COMPLETE`가 될 때까지 기다린 뒤 다시 저장합니다.
[변경 보고서 읽기](/docs/iac-diff-dash/skills/iac-diff-status)
