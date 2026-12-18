---
remarp: true
title: "키워드 카드 확인"
lang: ko
---

## 슬라이드 카드와 단계 카드

- 첫째{.click}
- 둘째{.click}

<template class="card">도입 ↓ 첫째 요점 ↓ 둘째 요점</template>
<template class="card" data-step="2">둘째 전용 키워드</template>
<div class="card">레이아웃 카드</div>

:::notes
도입 말입니다.↓
첫째를 말합니다.↓
둘째를 말합니다.
:::

---

## 레이아웃 카드만

<div class="card">보이는 카드</div>
<div class="card" hidden>숨긴 카드</div>
<div class="card" style="display:none">감춘 레이아웃 카드</div>
<aside class="card">곁들인 카드</aside>

:::notes
레이아웃 노트입니다.
:::

---

## 단계 카드만

- 하나{.click}
- 둘{.click}
- 셋{.click}

<template class="card" data-step="1">하나 키워드</template>
<template class="card" data-step="3">셋 키워드</template>
<template class="card" data-step="x">잘못된 단계</template>

:::notes
단계 카드 노트↓하나↓둘↓셋
:::

---

## 명시 카드

<div class="card" data-remarp-card style="display:none">명시 카드
  둘째 줄</div>

:::notes
명시 카드 노트
:::

---

## 카드 없음

끝입니다.

:::notes
마지막 노트입니다.
:::
