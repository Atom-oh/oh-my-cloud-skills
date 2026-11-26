---
title: "pr-dash 설치"
---

# pr-dash 설치

실제 결과를 보려면 풀 리퀘스트가 있는 GitHub 저장소를 여세요. 패널과 텍스트 보고서 모두 GitHub CLI를 사용합니다. `gh auth status`로 해당 저장소 호스트의 로그인 상태를 확인하세요.

## Claude Code {#claude-code}

패널을 사용하려면 Claude Code 2.1.287 이상이 필요합니다. Claude Code에서 다음 명령을 실행한 뒤 새 세션을 시작하세요.

```text
/plugin marketplace add Atom-oh/oh-my-cloud-skills
/plugin install pr-dash@oh-my-cloud-skills
```

PR 브랜치에서 `/pr-dash`를 열거나 PR 번호를 지정하세요. 표시된 브랜치와 HEAD 커밋이 풀 리퀘스트와 일치하는지 확인하세요. `r`을 누르면 최신 상태를 가져옵니다.

## Codex {#codex}

터미널에서 마켓플레이스를 추가하세요.

```bash
codex plugin marketplace add Atom-oh/oh-my-cloud-skills
```

`/plugins`를 Codex에서 열어 `pr-dash`를 설치하고 새 스레드를 시작하세요. 스킬 선택기에서 `pr-dash:pr-status`를 선택한 뒤 텍스트 보고서를 요청하세요.

## 첫 결과 확인하기 {#first-result}

상태가 표시되지 않으면 같은 디렉터리에서 `gh pr view`를 실행하세요. 브랜치에 연결된 PR이 있는지 알 수 있습니다. PR이 있는 브랜치를 열거나 번호를 지정한 뒤 다시 조회하세요. [상태 보고서 읽기](/docs/pr-dash/skills/pr-status)
