---
sidebar_position: 11
title: "Remarp 게시 스킬"
---

# Remarp 게시 스킬

Remarp 플랫폼(`presentation.atomai.click`)에 이미 게시된 덱을 고쳐 다음 버전으로 다시 게시합니다. 이 스킬은 `remarp` 명령줄 클라이언트를 감쌉니다. 덱을 새 폴더로 받아 요청한 내용을 고치고, 미리 보고, 게시 전 요약을 보여 준 뒤 확인을 받은 경우에만 게시합니다.

평소 말투로 요청하면 됩니다. 예: "EKS 덱 3번 슬라이드 날짜 고쳐서 게시해", "이 Remarp 덱 고쳐서 게시해".

## CLI 설치 {#install-the-cli}

스킬은 `PATH`, `~/.local/bin/`, 스킬이 관리하는 사본 순서로 `remarp`를 찾습니다. 찾지 못하면 먼저 물어본 뒤 공개 클라이언트의 일부만 `~/.local/share/remarp-cli/`에 받아 `~/.local/bin/remarp`로 연결합니다. 이후 업데이트는 그 사본을 최신으로 당기는 방식이며, 새 버전이 있으면 스킬이 알려 줍니다. `git`과 Python 3.9 이상이 필요합니다.

## 로그인 {#sign-in}

스킬은 비밀번호를 묻지 않습니다. 로그인되어 있지 않으면 직접 터미널 창에서 실행할 명령을 보여 줍니다.

```bash
~/.local/bin/remarp login
```

새 계정의 첫 로그인에서는 그 터미널에서 새 비밀번호를 정합니다. 로그인은 최대 30일 유지됩니다.

## 진행 순서 {#what-happens}

1. 슬러그, 제목 또는 주소로 덱을 찾고, 요청이 모호하면 편집할 수 있는 덱 목록을 보여 줍니다.
2. `~/remarp-work/<slug>-<time>/deck/`으로 받고, 손대지 않은 `baseline/` 사본과 스크린샷용 `review/` 폴더를 함께 만듭니다.
3. 요청한 부분만 고치고 원래 레이아웃, 스타일, 스크립트, 슬라이드 순서는 그대로 둡니다. Remarp 소스 덱은 Markdown을 고쳐 다시 빌드하고, HTML 덱은 그 자리에서 고칩니다.
4. 덱을 로컬에서 띄워 바뀐 슬라이드를 캡처하고 원본과 비교합니다.
5. 바뀐 파일 목록을 보여 주고, Remarp Mac 앱이 게시 전 점수 검사를 제공하면 실행합니다. 없으면 점수를 건너뛰었다고 요약에 적습니다.
6. 덱, 바뀐 내용, 검사 결과를 보여 주고 확인을 요청합니다.
7. 게시한 뒤 새 버전과 주소를 알려 줍니다.

## 안전 규칙 {#safety}

고객 덱은 원래 고객을 유지합니다. 스킬은 고객을 만들거나 편집자를 바꾸거나 고객 비밀번호를 다루지 않습니다. `--overwrite`, `--allow-common-changes`, `--refresh-viewer`는 먼저 묻지 않고 붙이지 않습니다. 받은 뒤 다른 사람이 덱을 게시했거나 공용 `common/` 파일이 바뀌게 되면 아무것도 게시하지 않고 어떻게 할지 묻습니다. 내용을 크게 고친 경우에는 게시 전에 content-review PASS가 필요하며, 오타나 날짜 같은 작은 수정은 예외입니다.

같은 덱을 Remarp Mac 앱에서도 편집한다면, 명령줄로 게시한 뒤 앱의 서버 발표자료에서 덱을 다시 여세요.

[스킬, 도우미, 안전 규칙](https://github.com/Atom-oh/oh-my-cloud-skills/blob/main/plugins/aws-content-plugin/skills/remarp-publish/SKILL.md)
