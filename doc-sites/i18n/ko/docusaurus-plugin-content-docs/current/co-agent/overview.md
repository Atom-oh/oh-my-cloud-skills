---
sidebar_position: 1
title: "co-agent"
---

{/* 영문 개편 이전의 섹션 링크를 유지합니다. */}
<span id="co-agent-개요" />
<span id="구성-요소" />
<span id="에이전트-5개" />
<span id="스킬-3개" />
<span id="명령-6개" />
<span id="사전-요구사항-선택적--있는-것만-사용" />
<span id="일곱-가지-모드" />
<span id="의장-원칙-chair-principle" />
<span id="판정-기준-review-모드" />
<span id="패널-설정-co-agentconfigure" />
<span id="현재-기본값-co-agentdefaultsjson" />
<span id="ai-컨텍스트-동기화-co-agentsync-context" />
<span id="auto-invocation-키워드" />


# co-agent

외부 AI 검토를 통해 추가 의견, 의사결정, ADR, 구현 파이프라인을 지원합니다. 현재 호스트가 작업을 주도합니다.

## 6가지 스킬 모드 {#six-skill-modes}

| 모드 | 결과 | 실행 조건 |
| --- | --- | --- |
| `review` | 근거로 검증한 발견 사항과 의견 차이 | 사용 가능한 외부 AI 활용, 안내 후 단독 진행 허용 |
| `decide` | 대안 비교와 호스트의 권고 | 사용 가능한 외부 AI 활용, 안내 후 단독 진행 허용 |
| `adr` | 대안, 절충점, ADR 초안 | 사용 가능한 외부 AI 활용, 안내 후 단독 진행 허용 |
| `sync-context` | 공유 AGENTS.md와 Kiro steering 브리지 | 반대 호스트의 교차 검토와 로컬 후보 파일 검증 |
| `consensus` | 계획·최종 검토 게이트를 거치는 호스트 구현 | READY 외부 AI 필수 |
| `harness` | 자격을 갖춘 외부 AI 또는 명시적으로 선택한 호스트 모드의 작업 트리 구현 | 최신 READY 상태의 raw CLI 검토자 필수, 호스트가 검증과 커밋 담당 |

자격을 갖춘 READY 구현자가 없으면 harness에서 `--allow-host-implementation`으로
승인된 호스트 모드를 명시적으로 선택해야 합니다. 먼저 설정과 준비 상태의 오류를
해결해야 합니다. 두 모드 모두 최신 상태이며 게이트 참여 자격을 갖춘 검토자가 필요합니다.
[harness 계약](https://github.com/Atom-oh/oh-my-cloud-skills/blob/main/plugins/co-agent/commands/harness.md)을 참고합니다.

`/co-agent:setup`은 게이트가 있는 워크플로 실행 전에 설치·인증된 외부 AI CLI를 시험하고 준비 상태를 기록하는 별도 명령입니다.

Claude Code 세션은 Claude가, Codex 세션은 Codex가 주도합니다. 호스트는 자신을 외부 AI로 호출하지 않습니다. 외부 응답은 참고 의견입니다. 호스트가 근거를 확인하고 발견 사항의 출처를 표시하며 의미 있는 의견 차이를 보고합니다.

활성 CLI 후보는 Kiro와 반대편 호스트 CLI입니다. Claude가 호스트이면 Codex를,
Codex가 호스트이면 Claude를 사용합니다. Antigravity(`agy`)와 기존 Gemini CLI는
지원이 종료되었습니다. 기존 제공자 설정을 옮긴 뒤 준비 상태를 다시 확인합니다.
지원되는 외부 AI와 구현 방식은 [v2.0.0 마이그레이션 가이드](/docs/releases/v2.0.0#co-agent-migration)에서
설명합니다.

## Kiro 작업 범위 {#kiro-task-scope}

Kiro는 적격한 AWS 작업에서만 패널에 참여합니다. AWS 아키텍처 검토, AWS 리소스 검토, AWS CDK나 Terraform 작성이 해당합니다. 기본값은 비활성이므로 패널 설정에서 켠 뒤 `CO_AGENT_TASK_SCOPE`로 알맞은 작업 범위를 선택합니다(`aws-architecture-review`, `aws-resource-review`, `aws-cdk-authoring`, `aws-terraform-authoring`). 이 제한은 준비 상태 확인과 외부 AI 호출 전에 적용되며, 저장된 프로필이 Kiro를 켜 두었더라도 같습니다. 일반 검토, ADR, 문서 작성, 관련 없는 구현에는 반대편 호스트 CLI만 사용합니다. 여러 성격이 섞인 작업에서는 Kiro에게 적격한 AWS 부분만 전달합니다. 기본으로 제공되는 모델 목록은 비어 있어서, `models` 목록을 지정하기 전까지 각 CLI는 자체에 설정된 모델로 실행됩니다.

## 구성 요소 {#components}

기준 `co-agent` 스킬은 중복된 조정 에이전트 대신 현재 호스트에서 실행됩니다.
Claude 패키지에는 `gate-chair`, `pr-autofix-planner`, `pr-autofix-implementer`의
세 에이전트가 있습니다. 판단, 읽기 전용 계획, 편집 전용 구현의 권한 경계는
계속 분리합니다. 소스 스킬은 `co-agent`, `pr-autofix`, `decision-reconcile`의
세 가지이며 소스 명령 다섯 개가 나머지 워크플로를 제공합니다. Codex는 명령
래퍼와 에이전트 절차를 포함한 생성 진입점 스킬 11개를 제공하며, 이를 네이티브
에이전트로 등록하지 않습니다.

기존 `co-agent:co-agent` 페르소나와 `harness-analyst`는 폐지되었습니다. 작업
조정에는 `/co-agent`를, 실행 기록의 자문 분석에는
`/co-agent:configure analyze [session-dir]`를 사용합니다. 유지되는 작업자와
모델·메모리 동작은 [역할 및 마이그레이션](/docs/co-agent/agents/co-agent)을
참고합니다. 의사결정 조정의 동적 검토 관점 네 가지는 변경되지 않으며, 별도로
등록된 에이전트 수에 포함하지 않습니다.

## 설정 및 게이트 {#configuration-and-gates}

`/co-agent:configure`로 병합된 설정, 출처, 호스트별 외부 AI 가용성을 확인합니다. 기본 설정 파일은 프로필, 모델 목록, effort, 시간 제한, 컨텍스트 한도, 호출 예산, 재시도 한도를 정의합니다. deep 프로필은 외부 AI별 여러 모델을 사용할 수 있고 default 프로필은 단일 모델 설정을 사용합니다. 설정 문자열만으로 제공자가 지원하는 모델 목록을 추정하지 않습니다.

`/co-agent:configure analyze [session-dir]`는 harness/consensus 기록을 읽고
근거에 기반한 설정 변경을 제안하지만 직접 적용하지 않습니다. 기록된 실행이
세 번 미만이면 관찰 결과만 보고합니다. 제안 적용은 별도로 승인이 필요한 설정
변경입니다.

[기준 기본 설정](https://github.com/Atom-oh/oh-my-cloud-skills/blob/main/plugins/co-agent/skills/co-agent/co-agent.defaults.json)

`pr_gate.enabled`와 `push_gate.enabled`는 기본적으로 꺼져 있습니다. 이 선택적 로컬 훅은 필수 CI 및 브랜치 보호와 별개입니다. 필수 검토 범위가 누락되거나 검토가 실패했거나 오래된 결과만 있다면 성공한 검토로 간주하지 않습니다.

## 컨텍스트 동기화 {#context-synchronization}

`/co-agent:sync-context`는 간결하게 검토된 `AGENTS.md` 하나를 유지합니다. 호스트와 사용 가능한 반대편 호스트 검토자가 같은 비밀 없는 근거로 각자 초안을 쓰고 서로 교차 검토하며, 호스트가 200줄과 10 KiB 이하의 후보 하나로 정리합니다. 후보는 파일을 교체하기 전에 `check_ai_context.py --check-candidate`로 검증하고, 게시 후에는 잔여 파일 비밀 점검을 실행합니다. co-agent 마커가 없는 수동 작성 파일은 보호하며, `.kiro/steering/project-context.md`는 공유 파일을 가리키는 브리지를 유지합니다. 컨텍스트 초안 작성에는 Kiro를 사용하지 않습니다. `CLAUDE.md`에서 요약한 예전 `AGENTS.md`도 소스 해시 불일치 감지를 포함해 계속 검증합니다. 자동 동기화 안내를 사용하려면 `/co-agent:configure set autosync on`을 실행합니다.

## 관련 워크플로 {#related-workflows}

[PR 자동 수정](/docs/co-agent/skills/pr-autofix)은 검토 피드백을 반영합니다. [의사결정 조정](/docs/co-agent/skills/decision-reconcile)은 ADR 간 또는 ADR과 현재 코드 사이의 모순을 찾습니다. 일반적인 코드 검토나 단순한 “decide” 요청만으로 다중 AI 패널을 호출하지 않습니다. 외부 AI 의견이 필요하면 co-agent를 명시적으로 호출합니다.
