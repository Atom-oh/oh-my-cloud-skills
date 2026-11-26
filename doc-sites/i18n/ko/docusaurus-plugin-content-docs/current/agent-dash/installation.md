---
title: "agent-dash 설치"
---

# agent-dash 설치

Claude Code 패널은 현재 세션의 에이전트를 관찰합니다. Codex의 텍스트 조회는 현재 사용자가 접근할 수 있는 Claude Code 팀·작업 파일을 읽습니다. 작업을 확인할 호스트를 선택하세요.

## Claude Code {#claude-code}

패널을 사용하려면 Claude Code 2.1.300 이상이 필요합니다. Claude Code에서 다음 명령을 실행한 뒤 새 세션을 시작하세요.

```text
/plugin marketplace add Atom-oh/oh-my-cloud-skills
/plugin install agent-dash@oh-my-cloud-skills
```

터미널 또는 데스크톱 앱에서 `/agent-dash`를 여세요. 작업 중인 에이전트가 있으면 지도에 카드가 표시됩니다. `m`을 누르면 유휴 상태와 완료된 에이전트도 포함하는 목록으로 전환합니다.

## Codex {#codex}

터미널에서 마켓플레이스를 추가하세요.

```bash
codex plugin marketplace add Atom-oh/oh-my-cloud-skills
```

`/plugins`를 Codex에서 열어 `agent-dash`를 설치하고 새 스레드를 시작하세요. 스킬 선택기에서 `agent-dash:agent-status`를 선택한 뒤 텍스트 보고서를 요청하세요.

## 첫 결과 확인하기 {#first-result}

작업 중인 에이전트가 없으면 지도는 비어 있습니다. Codex에서 팀이 없다고 나오면 읽을 수 있는 활성 Claude Code 팀 명단이 없는 상태입니다. 팀이 실행 중이지 않아도 스킬 선택기에서 설치 여부를 확인할 수 있습니다. [팀 명단 읽기](/docs/agent-dash/skills/agent-status)
