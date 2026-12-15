/// The page a phone opens from the QR code: big previous/next buttons and swipes, the presenter
/// card (position, notes with ↓ marks, the next slide, elapsed time), go to the first slide and a
/// black screen. Self-contained: no file or script is loaded from anywhere else. Note text is
/// placed with textContent, never as markup.
enum RemotePage {
    static let html = #"""
<!doctype html>
<html lang="ko"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="dark">
<meta name="apple-mobile-web-app-capable" content="yes">
<title>remarp 리모컨</title>
<style>
  :root { --bg: #0f1115; --card: #1a1d24; --line: #2a2f39; --text: #eef1f6; --dim: #9aa3b2;
          --accent: #ff9f2e; --go: #2f7df6; --warn: #e5484d; }
  * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
  html, body { margin: 0; height: 100%; background: var(--bg); color: var(--text);
               font: 16px/1.5 -apple-system, "Apple SD Gothic Neo", "Noto Sans KR", system-ui, sans-serif; }
  body { display: flex; flex-direction: column; height: 100dvh; overflow: hidden;
         padding: env(safe-area-inset-top) 0 env(safe-area-inset-bottom); user-select: none; -webkit-user-select: none; }
  header { display: flex; align-items: center; gap: 10px; padding: 10px 16px 6px; }
  #dot { width: 10px; height: 10px; border-radius: 50%; background: var(--dim); flex: none; }
  #dot.on { background: #30c76b; } #dot.off { background: var(--warn); }
  #deck { flex: 1; min-width: 0; color: var(--dim); font-size: 14px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  #timer { font: 600 20px ui-monospace, Menlo, monospace; color: var(--text); background: var(--card); border: 1px solid var(--line);
           border-radius: 10px; padding: 4px 10px; }
  #timer.paused { color: var(--accent); }
  #timer.paused::before { content: "⏸ "; }
  main { flex: 1; min-height: 0; display: flex; flex-direction: column; gap: 10px; padding: 4px 16px 10px; overflow-y: auto; }
  .top { display: flex; align-items: baseline; gap: 12px; }
  #pos { font: 700 34px/1.1 -apple-system, system-ui, sans-serif; letter-spacing: -0.5px; }
  #pos small { font-size: 18px; color: var(--dim); font-weight: 600; }
  #cue { font-size: 13px; color: var(--dim); }
  #cue.more { color: var(--accent); }
  #title { margin: 0; font-size: 18px; font-weight: 650; line-height: 1.35; word-break: keep-all; }
  #notes { flex: 1; min-height: 80px; overflow-y: auto; -webkit-overflow-scrolling: touch; background: var(--card);
           border: 1px solid var(--line); border-radius: 14px; padding: 14px 16px; font-size: 19px; line-height: 1.65;
           white-space: pre-wrap; word-break: keep-all; user-select: text; -webkit-user-select: text; }
  #notes.empty { color: var(--dim); font-size: 16px; }
  #notes .mark { display: inline-block; background: var(--accent); color: #111; font-weight: 800; font-size: .8em;
                 padding: 0 .4em; margin: 0 .15em; border-radius: .35em; line-height: 1.4; }
  #notes .now { background: rgba(255,159,46,.22); border-radius: 4px; box-shadow: 0 0 0 2px rgba(255,159,46,.22); }
  #next { display: flex; gap: 12px; align-items: center; background: var(--card); border: 1px solid var(--line);
          border-radius: 14px; padding: 8px; min-height: 72px; }
  #thumb { width: 112px; aspect-ratio: 16 / 9; border-radius: 8px; background: #000; object-fit: contain; flex: none; }
  #thumb[hidden] { display: none; }
  #next small { display: block; color: var(--dim); font-size: 12px; }
  #nextTitle { font-size: 15px; font-weight: 600; display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; }
  #banner { margin: 0 16px 8px; padding: 10px 14px; border-radius: 12px; background: #3a2a12; color: #ffd9a8; font-size: 14px; }
  #banner.bad { background: #3b1518; color: #ffc9cb; }
  #hint { margin: 0 16px 6px; color: var(--dim); font-size: 12px; text-align: center; }
  footer { padding: 0 16px 14px; display: flex; flex-direction: column; gap: 10px; }
  .aux { display: flex; gap: 10px; }
  .aux button { flex: 1; height: 48px; font-size: 15px; }
  .nav { display: flex; gap: 10px; }
  .nav button { height: 112px; font-size: 26px; font-weight: 700; }
  #prev { flex: 1; } #go { flex: 1.6; background: var(--go); border-color: var(--go); color: #fff; }
  button { font: inherit; color: var(--text); background: var(--card); border: 1px solid var(--line); border-radius: 16px;
           touch-action: manipulation; }
  button:active { filter: brightness(1.35); transform: scale(.985); }
  button:disabled { opacity: .4; }
  /* White on #c62f35 is 5.4:1, enough for the 15 px label (--warn is 3.9:1). */
  #black.on { background: #c62f35; border-color: #c62f35; color: #fff; }
  /* Short screens (landscape, large text): the card scrolls and the buttons shrink instead of overlapping. */
  @media (max-height: 560px) {
    #notes { min-height: 48px; }
    .nav button { height: 64px; font-size: 20px; }
    .aux button { height: 40px; }
  }
  #wake { position: fixed; width: 1px; height: 1px; opacity: .01; pointer-events: none; left: 0; bottom: 0; }
</style>
</head>
<body>
<header>
  <span id="dot" aria-hidden="true"></span>
  <span id="deck">연결 중…</span>
  <button id="timer" type="button" aria-label="경과 시간 00:00, 눌러서 일시정지">00:00</button>
</header>
<div id="banner" role="alert" hidden></div>
<main id="card">
  <div class="top" aria-live="polite"><span id="pos">–</span><span id="cue"></span></div>
  <h1 id="title"></h1>
  <section id="notes" class="empty" aria-label="발표자 노트">노트를 기다리는 중…</section>
  <section id="next" aria-label="다음 슬라이드">
    <img id="thumb" alt="" hidden>
    <div><small>다음 슬라이드</small><span id="nextTitle">–</span></div>
  </section>
</main>
<p id="hint" role="status" hidden></p>
<footer>
  <div class="aux">
    <button type="button" data-c="first">처음부터</button>
    <button type="button" id="black" data-c="blackout">화면 가리기</button>
  </div>
  <div class="nav">
    <button type="button" id="prev" data-c="prev">이전</button>
    <button type="button" id="go" data-c="next">다음</button>
  </div>
</footer>
<video id="wake" muted playsinline loop preload="auto" src="data:video/mp4;base64,AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAANCbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAD6AAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAm10cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAD6AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAABAAAAAQAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAA+gAAAAAAABAAAAAAHlbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAABAAAABAABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABkG1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAVBzdGJsAAAAuHN0c2QAAAAAAAAAAQAAAKhhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAABAAEABIAAAASAAAAAAAAAABFExhdmM2My4xLjEwMiBsaWJ4MjY0AAAAAAAAAAAAAAAAGP//AAAALmF2Y0MBQsAK/+EAFmdCwArZHsBEAAADAAQAAAMAEDxImSABAAVoy4PLIAAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAAWOAAAAAAAAABhzdHRzAAAAAAAAAAEAAAAIAAAgAAAAABRzdHNzAAAAAAAAAAEAAAABAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAAIAAAAAQAAADRzdHN6AAAAAAAAAAAAAAAIAAAChgAAAAoAAAAKAAAACQAAAAkAAAAJAAAACQAAAAkAAAAUc3RjbwAAAAAAAAABAAADcgAAAGF1ZHRhAAAAWW1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALGlsc3QAAAAkqXRvbwAAABxkYXRhAAAAAQAAAABMYXZmNjMuMS4xMDIAAAAIZnJlZQAAAs9tZGF0AAACcAYF//9s3EXpvebZSLeWLNgg2SPu73gyNjQgLSBjb3JlIDE2NSByMzIyMiBiMzU2MDVhIC0gSC4yNjQvTVBFRy00IEFWQyBjb2RlYyAtIENvcHlsZWZ0IDIwMDMtMjAyNSAtIGh0dHA6Ly93d3cudmlkZW9sYW4ub3JnL3gyNjQuaHRtbCAtIG9wdGlvbnM6IGNhYmFjPTAgcmVmPTMgZGVibG9jaz0xOjA6MCBhbmFseXNlPTB4MToweDExMSBtZT1oZXggc3VibWU9NyBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0xIG1lX3JhbmdlPTE2IGNocm9tYV9tZT0xIHRyZWxsaXM9MSA4eDhkY3Q9MCBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21hX3FwX29mZnNldD0tMiB0aHJlYWRzPTEgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0wIHdlaWdodHA9MCBrZXlpbnQ9MjUwIGtleWludF9taW49MiBzY2VuZWN1dD00MCBpbnRyYV9yZWZyZXNoPTAgcmNfbG9va2FoZWFkPTQwIHJjPWNyZiBtYnRyZWU9MSBjcmY9MjMuMCBxY29tcD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAAgAAAAA5liIQFf///D0UAAULfgAAAAAZBmjgK+oAAAAAGQZpUAr6gAAAABUGaYBX1AAAABUGagBT1AAAABUGaoBT1AAAABUGawBT1AAAABUGa4BL1"></video>
<script>
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var parts = location.pathname.split('/');
  // A reload keeps the device key the page put in its address. A different token in the
  // address is a QR code scanned again (a new presentation): it wins over a stored key.
  var stored = sessionStorage.getItem('remarp-key'), fromPath = parts[1] === 'r' ? parts[2] : '';
  var token = fromPath || stored || '';
  if (stored && fromPath && stored !== fromPath) sessionStorage.removeItem('remarp-key');
  var socket = null, retry = 0, failures = 0, finished = false, timer = null, lastMessage = 0;
  var state = null, baseElapsed = 0, receivedAt = 0;

  function banner(text, bad) {
    var b = $('banner');
    b.hidden = !text; b.textContent = text || ''; b.className = bad ? 'bad' : '';
  }
  function dot(kind) { $('dot').className = kind || ''; }
  function setEnabled(on) {
    document.querySelectorAll('button[data-c]').forEach(function (b) { b.disabled = !on; });
  }

  function connect() {
    if (finished) return;
    clearTimeout(timer);
    try { if (socket) socket.close(); } catch (e) {}
    var ws = new WebSocket('ws://' + location.host + '/ws/' + token);
    socket = ws;
    ws.onopen = function () { retry = 0; failures = 0; lastMessage = Date.now(); dot('on'); banner(''); setEnabled(true); };
    ws.onmessage = function (event) {
      lastMessage = Date.now();
      var m; try { m = JSON.parse(event.data); } catch (e) { return; }
      if (m.type === 'welcome' && m.key) {
        token = m.key;
        sessionStorage.setItem('remarp-key', token);
        history.replaceState(null, '', '/r/' + token);
      } else if (m.type === 'state') {
        render(m);
      }
    };
    ws.onclose = function (event) {
      if (socket !== ws) return;
      socket = null; dot('off'); setEnabled(false);
      if (event.code === 4000) return end('발표가 끝났습니다. 다시 발표하면 Mac에서 새 QR 코드를 스캔하세요.');
      if (event.code === 4001) return end('Mac에서 이 기기의 연결을 끊었습니다. 다시 쓰려면 새 QR 코드를 스캔하세요.');
      if (event.code === 4003) return end('Mac에서 리모컨을 껐습니다. 다시 쓰려면 Mac에서 새 QR 코드를 스캔하세요.');
      if (event.code === 4002) return end('다른 탭에서 이 리모컨을 열었습니다. 이 탭은 닫아도 됩니다.', true);
      failures += 1;
      banner('Mac과 연결이 끊겼습니다. 다시 연결하는 중…');
      if (failures >= 3) {
        // A refused handshake looks like any other failure to a script; ask the server.
        fetch('/ping/' + token, { cache: 'no-store' }).then(function (r) {
          if (r.status === 401) end('이 주소는 더 이상 쓸 수 없습니다. Mac에서 QR 코드를 다시 스캔하세요.');
          else if (r.status === 503) banner('연결할 수 있는 기기 수를 넘었습니다. Mac에서 다른 기기의 연결을 끊으면 자동으로 연결합니다.', true);
        }).catch(function () {});
      }
      var delay = Math.min(5000, 400 * Math.pow(2, retry++));
      timer = setTimeout(connect, delay);
    };
  }
  // Stop for good. `keep`: the device key still works in another tab, so only this tab stops.
  function end(text, keep) {
    finished = true; banner(text, true); dot('off'); setEnabled(false);
    var t = $('timer');
    t.disabled = true; t.setAttribute('aria-label', '경과 시간 ' + t.textContent + ', 연결 끊김');
    if (!keep) sessionStorage.removeItem('remarp-key');
  }

  // The Mac sends something at least every 8 s; silence means the socket died quietly
  // (Wi-Fi roaming, the phone sleeping), so start over.
  setInterval(function () {
    if (!finished && socket && socket.readyState === 1 && Date.now() - lastMessage > 20000) socket.close();
    tickTimer();
  }, 500);
  document.addEventListener('visibilitychange', function () {
    if (document.visibilityState !== 'visible') return;
    requestWake();
    if (!finished && (!socket || socket.readyState > 1)) { retry = 0; connect(); }
  });

  function send(command) {
    if (!socket || socket.readyState !== 1) return;
    socket.send(JSON.stringify({ type: 'command', command: command }));
    if (navigator.vibrate) navigator.vibrate(12);
  }

  function pad(n) { return n < 10 ? '0' + n : '' + n; }
  function tickTimer() {
    if (!state || finished) return;
    var s = baseElapsed + (state.paused ? 0 : Math.floor((Date.now() - receivedAt) / 1000));
    var h = Math.floor(s / 3600), text = (h ? h + ':' : '') + pad(Math.floor(s / 60) % 60) + ':' + pad(s % 60);
    if ($('timer').textContent !== text) $('timer').textContent = text;
    var label = (state.paused ? '일시정지됨 ' : '경과 시간 ') + text + (state.paused ? ', 눌러서 계속' : ', 눌러서 일시정지');
    if ($('timer').getAttribute('aria-label') !== label) $('timer').setAttribute('aria-label', label);
  }

  var shownNotes = null, shownStep = null;
  function renderNotes(text, step, more) {
    var box = $('notes');
    var key = text + '\u0000' + step + '\u0000' + more;
    if (key === shownNotes) return;
    var sameText = shownNotes !== null && shownNotes.split('\u0000')[0] === text;
    shownNotes = key;
    box.textContent = '';
    if (!text) { box.className = 'empty'; box.textContent = '노트 없음'; return; }
    box.className = '';
    var pieces = text.split('↓'), now = [];
    pieces.forEach(function (piece, i) {
      if (i > 0) { var mark = document.createElement('span'); mark.className = 'mark'; mark.textContent = '↓' + i; box.appendChild(mark); }
      var span = document.createElement('span');
      span.textContent = piece;
      // The text after the step-th ↓ is what to say now; at the slide's last step, all the rest.
      if (step !== null && step !== undefined && pieces.length > 1 &&
          (i === Math.min(step, pieces.length - 1) || (more === false && i >= step))) { span.className = 'now'; now.push(span); }
      box.appendChild(span);
    });
    if (now.length) now[0].scrollIntoView({ block: 'center', behavior: sameText ? 'smooth' : 'auto' });
    else if (!sameText) box.scrollTop = 0;
  }

  function render(m) {
    state = m; baseElapsed = m.elapsed || 0; receivedAt = Date.now();
    $('deck').textContent = m.deck || 'remarp';
    $('pos').textContent = '';
    var cur = document.createTextNode(m.total ? String(m.index + 1) : '–');
    var all = document.createElement('small'); all.textContent = m.total ? ' / ' + m.total : '';
    $('pos').appendChild(cur); $('pos').appendChild(all);
    $('title').textContent = m.title || '';
    $('cue').textContent = m.cue || '';
    $('cue').className = m.more ? 'more' : '';
    renderNotes(m.notes || '', m.step, m.more);
    if (m.nextIndex >= 0) {
      $('nextTitle').textContent = (m.nextIndex + 1) + '. ' + (m.nextTitle || '제목 없음');
    } else {
      $('nextTitle').textContent = '마지막 슬라이드입니다';
    }
    var thumb = $('thumb');
    if (m.nextThumb !== undefined && m.nextThumb !== null && m.nextThumb === m.nextIndex) {
      var src = '/next/' + token + '.jpg?i=' + m.nextThumb;
      if (thumb.getAttribute('src') !== src) thumb.src = src;
      thumb.hidden = false;
    } else {
      thumb.hidden = true; thumb.removeAttribute('src');
    }
    $('black').className = m.blackout ? 'on' : '';
    $('black').textContent = m.blackout ? '화면 다시 보이기' : '화면 가리기';
    $('timer').className = m.paused ? 'paused' : '';
    $('go').disabled = $('prev').disabled = !socket;
    tickTimer();
  }

  document.querySelectorAll('button[data-c]').forEach(function (b) {
    b.addEventListener('click', function () { send(b.getAttribute('data-c')); requestWake(); });
  });
  $('timer').addEventListener('click', function () { send('pause'); });

  // Swipe left for next, right for previous, anywhere on the card.
  var sx = null, sy = null;
  $('card').addEventListener('touchstart', function (e) {
    if (e.touches.length !== 1) { sx = null; return; }
    sx = e.touches[0].clientX; sy = e.touches[0].clientY;
  }, { passive: true });
  $('card').addEventListener('touchend', function (e) {
    if (sx === null) return;
    var t = e.changedTouches[0], dx = t.clientX - sx, dy = t.clientY - sy;
    sx = null;
    if (Math.abs(dx) > 60 && Math.abs(dx) > Math.abs(dy) * 1.5) send(dx < 0 ? 'next' : 'prev');
  }, { passive: true });

  // Keep the screen on. The Wake Lock API needs a secure page, which a phone does not consider
  // http://<Mac address> to be, so a muted looping video started by a tap is the fallback.
  var lock = null, video = $('wake'), hinted = false;
  function hint(text) { $('hint').hidden = !text; $('hint').textContent = text || ''; }
  function requestWake() {
    if (navigator.wakeLock && window.isSecureContext) {
      if (lock) return;
      navigator.wakeLock.request('screen').then(function (l) {
        lock = l; hint('');
        l.addEventListener('release', function () { lock = null; });
      }).catch(function () { videoWake(); });
    } else {
      videoWake();
    }
  }
  function videoWake() {
    var p = video.play();
    if (p && p.then) p.then(function () { hint(''); }).catch(function () {
      if (!hinted) { hinted = true; hint('이 브라우저는 화면 꺼짐 방지를 지원하지 않습니다. 발표하는 동안 휴대폰 자동 잠금을 끄세요.'); }
    });
  }
  if (!(navigator.wakeLock && window.isSecureContext)) {
    hint('화면을 한 번 누르면 화면 꺼짐 방지를 켭니다.');
  }
  document.addEventListener('click', requestWake, { once: true });
  requestWake();

  setEnabled(false);
  if (!token) end('주소에 연결 정보가 없습니다. Mac에서 QR 코드를 다시 스캔하세요.');
  else connect();
})();
</script>
</body></html>
"""#
}
