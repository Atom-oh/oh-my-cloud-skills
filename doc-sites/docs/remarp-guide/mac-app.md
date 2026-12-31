---
sidebar_position: 2
title: "Slidory user guide (Remarp for Mac)"
---

# Slidory user guide (Remarp for Mac)

Slidory, the Remarp app for Mac, opens a deck, lets you edit it lightly, publishes it to the Remarp platform (`presentation.atomai.click`) and presents it, with translated captions if you want them. This guide covers release **0.3.21 (build 23)** of the personal channel. The app's labels are Korean; they appear here as you see them on screen. Items marked with a version, such as **0.3.20 or later**, need at least that version; if one is missing on your Mac, [update the app](#install-and-update).

The app is shown as **Slidory** in 0.3.25 or later; releases up to 0.3.24 are named remarp, so use the remarp menu there. The file is still `remarp.app`, and the install and publish commands keep the name `remarp`.

| I want to | Go to |
| --- | --- |
| Install or update the app | [Install and update](#install-and-update) |
| Open a file or a published deck | [Open a deck](#open-a-deck) |
| Publish a deck | [Publish](#publish) |
| Send a deck to someone, or protect it for a customer | [Share and customer passwords](#share) |
| Present | [Present](#present) |
| Show translated captions while presenting | [Translation captions](#translation-captions) |
| Use a phone as the remote | [Phone remote](#phone-remote) |
| Work with PDF files | [PDF](#pdf) |
| Sign in | [Sign in and accounts](#sign-in) |

## Install and update {#install-and-update}

You need an Apple Silicon Mac with macOS 13 or later; [translation captions](#translation-captions) need macOS 14.2 or later. In Terminal, run:

```bash
curl -fsSL https://presentation.atomai.click/mac/install.sh | sh
```

No GitHub account is needed. The installer downloads the latest personal release, checks its digest and signature, and installs `remarp.app` in `~/Applications`. If your only copy is in `/Applications` and you can write there, it updates that copy instead. Quit Slidory before running it again. Keep only one copy.

This build is signed with the "Remarp Personal" certificate and is **not notarized by Apple**. Opening Markdown decks also needs `python3` (Xcode Command Line Tools or Homebrew).

To update, choose **Slidory → 업데이트 확인…** (check for updates). The app also checks once every 24 hours while it runs. Turn on **업데이트 자동 설치** to download updates in the background and install them when you quit. Save your work, finish publishing and end the presentation first.

## Open a deck {#open-a-deck}

Drop a file or folder on the window, or use **파일 → 가져오기…** (⌘O) or **URL 열기…** (⇧⌘O). The app opens Remarp Markdown and block project folders, HTML decks, PDF and PPTX files, and deck URLs.

An import makes a working copy on this Mac. Saving changes the working copy, not your original file. The one exception is a built HTML deck, where **원본 HTML에 쓰기** writes back after you confirm. After the original changes, use **원본에서 새로고침** (⌘R).

The home screen's **발표자료** tab lists the public decks. You can browse and play them without signing in. **앱에서 발표** plays the published slides directly, and **열기** makes a local working copy, which needs sign-in. In 0.3.19 or later, a deck played with **앱에서 발표** shows the speaker notes that its published pages carry, in the presenter window and on a paired phone. A deck published from Markdown carries none.

In 0.3.24 or later, each row in that tab has a **발표** button that starts the talk from the first slide in one click. The star button adds a publication to **즐겨찾기**, and the last five you presented in the app appear under **최근 발표**. Both groups are at the top of the **전체** tab, are kept on this Mac for each account, and show only publications you can still list.

## Publish {#publish}

Publishing needs a [platform sign-in](#sign-in) and a saved working copy. A deck opened from a URL cannot be published as it is. In 0.3.19 or later, for a deck that was not made with Remarp, choose **파일 → 편집 가능한 사본 만들기…** and **원본 디자인 그대로 편집 (권장)**, then publish that copy. The publish window shows the source address; check the copyright and your permission to share first.

1. Choose **게시** in the toolbar, **파일 → 초안 게시…**, or **게시…** on a recent item on the home screen.
2. In **게시 대상**, choose a public folder (전체 공개) or a customer (고객 전용).
3. Type a new deck path, or select an existing deck to publish its next version. Choose **게시 내용 확인**.
4. Read the final confirmation: address, audience, version and check result. Nothing is uploaded until you confirm.

### Pre-publish check {#pre-publish-check}

The confirmation shows a score and up to four findings with slide numbers: empty or crowded slides, missing speaker notes, broken images, exposed keys and similar problems. The bands are 양호 (85 or more), 검토 권장 (70–84) and 수정 권장 (below 70); a critical finding is shown as 위험. The score is advice. It **never blocks publishing**, and it does not check whether the content is correct.

### Speaker notes in a published deck {#published-notes}

A deck made from Markdown, PDF or PPTX is published without speaker notes. A built HTML deck or another HTML page can carry notes inside the page, and everyone who can open the deck can read them; the app warns you before you confirm. Note edits that you made in the app to such a deck stay on this Mac.

### Publish again {#publish-again}

Publishing the same working copy again offers the deck you chose last time and creates its next version. **If someone published from the web or the CLI since your last publish, the app does not stop you:** it publishes the files on this Mac over those changes. It only stops with a conflict when a new version arrives after you have opened the publish window. Before you confirm, compare the current version number (현재 버전) with the one you expect. If it is newer, get that version from **내 게시본 관리 → 가져와서 열기** and edit that copy.

A version can hold up to 2,000 files, 100 MiB per file and 1 GiB in total.

### Rename or delete a published deck {#rename-and-delete}

In **내 게시본 관리**, **이름 변경…** changes only the listed title; the address stays. **삭제…** is offered for decks you own. It cannot be undone, and the deleted address cannot be used again. Your files on this Mac are not removed.

In 0.3.24 or later, choose **비공개** next to 모두, 전체 공개 and 고객 전용 to see only your private publications, grouped by where they will be released.

## Share and customer passwords {#share}

| Audience | Address | What the viewer needs |
| --- | --- | --- |
| Public (전체 공개) | `https://presentation.atomai.click/<deck>/` | Only the address |
| One customer (고객 전용) | `https://presentation.atomai.click/<customer>/<deck>/` | The address and the customer's password; no account |

A topic folder only changes where a public deck is listed, not its address. A customer's browser remembers the password for up to 30 days (Safari may forget it sooner). Signing in to the platform does not replace the customer password. Send the password separately from the link.

### Manage customer passwords {#customer-passwords}

Open **고객 관리…** on the home screen (shown to administrators), **Slidory → 고객 설정…**, or **고객 설정…** in the publish window.

- **Administrators** add a customer with **고객 추가**: a path of 2 to 63 lowercase letters, digits or hyphens, and a password. You type the password by default (at least 8 and at most 128 characters). Choose **자동 생성** to have the server generate one.
- **재설정** (reset) replaces the password. The old password stops working.
- Accounts that are allowed to view passwords can use **비밀번호 보기**. A copied password is removed from the clipboard after 60 seconds. If a password shows 확인 불가, an administrator has to reset it.

The platform's web dashboard (고객 관리) also lets an administrator type the password directly.

## Present {#present}

Press **발표 시작** (⌥⌘P) to start from the current slide, or **재생 → 처음부터 발표** (⇧⌥⌘P) to start from the first one. The **발표 방식** control in the toolbar chooses **자동 발표자 모드** (presenter view when you have two displays) or **전체 화면만** (slides only). 0.3.19 or later adds a third choice, **창 두 개로 발표** ([Two windows on one display](#two-windows)). The Mac does not sleep its display or lock during a presentation.

### One display {#one-display}

The slide fills the screen. For five seconds a hint shows **Esc 종료 · P 발표자 화면**. Press **P** to open the presenter view with the current slide, the next slide, notes and the timer, and press P again to return to the slide. If the note editor has the cursor, click outside it first.

With one display, **everything you see is what the audience sees** when your screen is projected or shared. Open the presenter view only for rehearsal. In 0.3.19 or later, for a video meeting you can use [two windows](#two-windows) instead and share only the slide window.

### Two windows on one display (0.3.19 or later) {#two-windows}

Set **발표 방식** to **창 두 개로 발표** to see the slide and the notes together on one display. The slide opens in a normal, resizable 16:9 window named **슬라이드**, and the presenter window opens beside it. Keys in either window, the pen and the phone remote drive the same deck.

- In a video meeting, share **only the 슬라이드 window**. Sharing the whole screen also shows your notes.
- **P** hides or shows the notes, **화면 맞바꾸기** changes sides, and closing either window ends the presentation. The next presentation opens the windows where you left them, while they still fit the display.
- With a second display connected, this mode presents like 자동 발표자 모드. If you unplug that display, the two windows open on the Mac.
- On a mirrored display the slide fills the screen alone and P only shows a short message. The two windows come back when mirroring ends.

How Zoom, Teams or Meet capture the slide window, also while it is covered or minimized, has not been checked on a real Mac. Try it in your meeting app first.

### Two displays {#two-displays}

Set the displays to **extend**, not mirror. The audience screen gets the slides and your Mac gets the presenter view. **화면 맞바꾸기** exchanges the two, including the notes. **P** hides or shows the presenter window. If the second display is unplugged in 자동 발표자 모드, the presenter view opens on the Mac unless the screens were exchanged; press P to show the slide.

### Mirroring and screen sharing {#mirroring}

When macOS reports mirroring, the presentation starts with the slide alone and P only shows a short message, so notes are not shown.

This protection has limits:

- A video meeting that shares your **whole screen** is not mirroring. If you press P on one display, the meeting sees your notes. Share only the slide window (in 0.3.19 or later, use [two windows on one display](#two-windows)), or use two displays and share the audience screen.
- If macOS reports **AirPlay** mirroring as one ordinary display, P would show the notes to the audience. Behavior on real HDMI and AirPlay hardware has not been verified.

Before a talk, check with the actual projector or meeting: press P and confirm what the audience sees.

### Controls during a presentation {#controls}

| Key | Action |
| --- | --- |
| Right / Space / PageDown | Next item or slide |
| Left / PageUp | Previous |
| Down / Up | Steps on the current slide |
| P | Presenter view on or off |
| A slide number, then Enter | Jump to that slide from the presenter window (0.3.19 or later); Esc drops the number |
| B | Black out the audience slide; press again to show it |
| F / ⌘F | Show or hide the deck's own menu on the audience slide |
| ⌥⌘T | [Translation captions](#translation-captions) on or off (0.3.20 or later) |
| O / I / U / Y | Pen / highlighter / eraser / magnifier |
| C | Clear the ink on the slide |
| ⌘+ / ⌘− | Larger or smaller notes |
| Esc | Turn the pen off; if it is off, end the presentation |

In 0.3.19 or later, you can also pick a slide in the next-slide preview of the presenter view: use its slide list (point at its top right corner), or click the preview and press Home or End. The audience screen and the phone move to that slide.

The pointer (laser) is on the presenter view's pen bar. These keys differ from the keys in a web browser, which depend on the framework version inside the deck. For decks built with this plugin's current framework, see [Keyboard shortcuts](./keyboard-shortcuts.md) and [Presenting a deck someone else created](../aws-content-plugin/presenter-guide.md). For other decks on `presentation.atomai.click`, see the [platform user guide (Korean)](https://github.com/Atom-oh/reactive_presentation/blob/main/platform/USER_GUIDE.md). Test your clicker before the talk.

## Translation captions (0.3.20 or later) {#translation-captions}

While people speak, Slidory can show a translation as captions at the bottom centre of the slide. It listens to the microphone and to the sound of this Mac, such as the other side of a video call. It is **off by default**, and while it is off nothing listens and nothing is sent. Read [what is sent to AWS](#caption-data) before you use it.

### What you need {#caption-requirements}

- **macOS 14.2 or later.** The rest of the app runs on macOS 13.
- **A platform sign-in with your own account.** The shared demo account cannot use translation. See [Sign in and accounts](#sign-in).
- **A network that lets port 8443 through** to the speech recognition server. Some company and guest networks block it. Slidory then says so; use another network, such as a phone's hotspot.
- **Permission for the microphone and for system audio.** macOS asks when you first turn translation on.

### Turn it on before a talk {#captions-before}

1. Check **실시간 번역** next to **발표 시작** in the toolbar, or under **앱에서 발표** on the home screen. Slidory checks your sign-in, account and limit and asks for the permissions right away. If something is missing, it tells you and clears the box.
2. Choose the [languages](#caption-languages) in the menu that appears beside the box.
3. Start the presentation and speak.

The box is cleared when the presentation ends and when the app restarts, so check it before each talk that needs captions.

Checking the box does **not** test port 8443. Before a talk, start a presentation on the network at the venue and confirm that captions appear.

### Spoken and caption languages {#caption-languages}

- **자동 (한국어 ↔ 영어)** is the default. Korean speech is captioned in English, and English speech in Korean.
- Otherwise choose the spoken language under **말하는 언어** (한국어, 영어, 일본어 or 중국어), then a different caption language under **번역 언어**.

Slidory remembers the languages. Changing them during a talk starts speech recognition again.

### During a talk {#captions-during}

Turn captions on or off with **실시간 번역** in the presenter window, or press **⌥⌘T** (**재생 → 실시간 번역**). On one display, where the presenter view would put your notes on screen, use ⌥⌘T: a short message appears on the slide, and so does any problem. The presentation goes on in every case.

- A caption appears after a sentence has been recognized and translated, not word by word. The last two lines are shown, each for 4 to 12 seconds depending on its length. On a real Mac, Korean and English captions were seen to appear after about 3 seconds.
- The captions are part of the slide window, so sharing only the **슬라이드** window in a video meeting is meant to include them. This has not been checked in a meeting app.
- **B** (화면 가리기) covers the captions with the slide. The phone remote does not show them.
- Translation turns off when the presentation ends, when you quit the app, when the Mac sleeps and after 10 minutes without speech. In 0.3.21 or later, it also turns off at once when you sign out or change the account; the presentation goes on.
- After a lost connection Slidory tries again up to three times. A sentence that cannot be translated is shown as it was said; if ten in a row fail, translation turns off.

### Daily limit {#caption-limits}

Each account has a daily limit, and there is also a limit across all users. Turning translation off and on again, or changing the language, starts a new session that counts toward it. When a limit is reached, the message tells you; wait until the time it shows. If it says that your account is already using translation, turn it off on the other Mac. End the presentation before you quit the app so that unused time is given back.

### What is sent to AWS {#caption-data}

- While translation is on, the sound from the microphone and from this Mac goes to **Amazon Transcribe** in Seoul, which writes it down.
- The platform does not offer a recognition server of its own today. If it starts to offer one for Korean (Whisper), the app also sends the sound to that server while Korean is spoken, without an app update.
- Each finished sentence, sometimes with up to two earlier sentences for context, goes to the platform, which translates it with an OpenAI model (GPT-6 Luna) on **Amazon Bedrock** or with **Amazon Translate**. The text can be processed outside Korea. Amazon Bedrock may keep the text for up to 30 days for automated abuse detection, in the Region that processed it; it does not share it with OpenAI.
- Slidory does not write the sound or the text to disk or to a log, and the platform's translation service stores neither. Amazon Transcribe and Amazon Translate may keep content to improve their quality, so do not tell people that nothing is stored.

**Tell the people in the room, or in the meeting, before you turn it on.**

## Phone remote {#phone-remote}

Use a phone to move slides and read your notes.

1. Sign in on the Mac and click **휴대폰 연결** next to 발표 시작.
2. Scan the QR code with the phone's camera. The phone needs no sign-in and can be on mobile data.
3. Start the presentation. Before that the phone shows a waiting card.

On the phone, **이전** and **다음** move; swipe up to step back and down to step forward (inside long notes a vertical swipe only scrolls). It also shows notes, the next slide, the timer, **처음부터** and **화면 가리기**.

- **Keep the QR code private.** Anyone who sees it can connect. With one display or a mirrored projector the code appears on that screen, so connect before you start projecting.
- With the internet relay, each code admits one phone and expires after two minutes; a new code appears for the next phone, up to four.
- A dropped connection, for example after the phone locks, comes back by itself while the remote is on. With the internet relay, reloading or closing the phone page needs a new QR code.
- Closing the QR window keeps the phone connected. Click the connection status in the toolbar to reopen it. **리모컨 끄기** or ending the presentation disconnects the phones; scan again next time.
- Without a platform sign-in, use **재생 → 휴대폰 연결 (같은 네트워크)…**. The phone and Mac must share a Wi-Fi network, macOS may ask to allow local network access, and the connection is not encrypted: people on that network could read your notes.

## PDF {#pdf}

- **Use a PDF or PowerPoint file as slides:** import it. Each PDF page becomes one picture (up to 500 pages). PPTX text, shapes, tables and pictures keep their positions, but fonts and some effects can differ. In 0.3.20 or later, shapes, connectors, arrowheads, shadows, gradients, SVG pictures, table styles and bar, line, area, pie and doughnut charts are drawn much closer to the original. Text and tables stay editable; charts become pictures that you cannot edit. In 0.3.21 or later, EMF and WMF pictures, such as tables pasted from Excel, are drawn too; you cannot edit their letters. An EMF or WMF picture that Slidory cannot draw completely, SmartArt and other charts, such as radar charts, leave an empty place that the import notice names. A deck you imported with an earlier version does not change; open the PPTX again. Check the preview before presenting.
- **Save a deck as a PDF:** the Mac app does not export PDF; the platform makes one for you. Each time you publish or restore a deck, it generates a PDF of that version within a few minutes, and decks that were already published have one too. In a browser, click **PDF로 저장** on the deck or on its card in the list to download the file. Before the PDF is ready, or if generating it failed, the button opens the browser's print dialog. The generated PDF leaves out speaker notes and hidden slides, and shows tabs, quizzes and steppers in their opening state. A customer deck's PDF needs the same password as the deck. See the [platform user guide (Korean)](https://github.com/Atom-oh/reactive_presentation/blob/main/platform/USER_GUIDE.md) for details.

## Sign in and accounts {#sign-in}

Choose **Slidory → 플랫폼에 로그인…** or **로그인…** on the home screen. If this Mac still holds a valid sign-in, it is restored right away. Otherwise a browser window opens the platform's sign-in page; Slidory itself never asks for your password. To use another account, sign out first.

- **Accounts are created by an administrator. There is no self sign-up.** If you have no account, ask your administrator. At your first sign-in you are asked to set a new password.
- The session lasts up to 30 days from sign-in and is stored encrypted on this Mac. **로그아웃** removes it.
- You need to sign in to publish, to open your own published decks and drafts, to manage customers, to use the internet phone relay and to use [translation captions](#translation-captions) (not with the shared demo account).
- On the web, signing in returns you to the page you started from, and the signed-in header links to customer materials and the publishing dashboard.

## Known limitations in 0.3.21 {#known-limitations}

- The public copy of a Markdown deck contains no speaker notes, so **앱에서 발표** shows none. Present from your working copy.
- Publishing again does not stop on a newer version made earlier on the web or with the CLI; see [Publish again](#publish-again).
- Full-screen start, mirroring, two windows and the phone remote were not all verified on real projectors, meeting apps and phones. Rehearse with your own equipment.
- On a real Mac, [translation captions](#translation-captions) were checked only to the extent that Korean and English captions appeared after about 3 seconds. The permission prompts, headphones, sound from a meeting app, projectors, screen sharing, other languages and translation quality have not been checked there. If macOS has system audio turned off for Slidory, it may deliver silence without an error: only your microphone is then captioned, and the app cannot say why. Check the permission in System Settings if the other side of a call gets no captions.
- The closer PPTX import was compared with LibreOffice output on Linux. It has not been checked on a real Mac or against PowerPoint; look through the imported deck before a talk.

Versions before 0.3.20 have no translation captions. If you are still on 0.3.18, **앱에서 발표** also shows no notes and picking a slide inside a presenter preview does not move the audience screen; [update the app](#install-and-update).

For the web pages and command line of [presentation.atomai.click](https://presentation.atomai.click/), see the [platform user guide (Korean)](https://github.com/Atom-oh/reactive_presentation/blob/main/platform/USER_GUIDE.md). For build, packaging and internal behavior, see the [Mac app README](https://github.com/Atom-oh/oh-my-cloud-skills/blob/main/tools/remarp-mac/README.md).
