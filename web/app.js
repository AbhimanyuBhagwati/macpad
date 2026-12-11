'use strict';

const $ = (id) => document.getElementById(id);

/* ------------------------------------------------------------------ *
 * Settings
 * ------------------------------------------------------------------ */

const DEFAULTS = {
  sens: 1, accel: 1, scrollSpeed: 1,
  natural: true, tapToClick: true, twoFingerRight: true, awake: true,
  live: true, autorun: true,
};
let settings = Object.assign({}, DEFAULTS);
try { Object.assign(settings, JSON.parse(localStorage.getItem('macpad') || '{}')); } catch {}
const saveSettings = () => {
  try { localStorage.setItem('macpad', JSON.stringify(settings)); } catch {}
};

/* ------------------------------------------------------------------ *
 * Connection
 * ------------------------------------------------------------------ */

let ws = null;
let wsPort = null;
let retries = 0;
let reconnectTimer = null;

async function connect() {
  clearTimeout(reconnectTimer);
  if (wsPort === null) {
    try {
      wsPort = (await (await fetch('config.json', { cache: 'no-store' })).json()).wsPort;
    } catch {
      wsPort = Number(location.port || 8080) + 1;
    }
  }
  setStatus('connecting', 'Connecting…');
  try {
    ws = new WebSocket(`ws://${location.hostname}:${wsPort}`);
  } catch {
    return scheduleReconnect();
  }
  ws.onopen = () => {
    retries = 0;
    setStatus('open', 'Connected');
    send({ t: 'hello' });
    pushConfig();
  };
  ws.onclose = () => { setStatus('closed', 'Offline'); scheduleReconnect(); };
  ws.onerror = () => {};
  ws.onmessage = (event) => {
    let message;
    try { message = JSON.parse(event.data); } catch { return; }
    if (message.t === 'did' && message.label) {
      flashHint(message.label);
      logVoice(message.label);
    }
    if (message.t === 'hello') {
      if (message.trusted === false) {
        setStatus('blocked', 'Allow Accessibility on Mac');
      } else {
        setStatus('open', message.host ? `Connected to ${message.host}` : 'Connected');
      }
    }
  };
}

function scheduleReconnect() {
  retries = Math.min(retries + 1, 10);
  reconnectTimer = setTimeout(connect, Math.min(400 * retries, 3000));
}

function send(message) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(message));
}

function pushConfig() {
  send({
    t: 'config',
    sensitivity: settings.sens,
    acceleration: settings.accel,
    scrollSpeed: settings.scrollSpeed,
    natural: settings.natural,
  });
}

function setStatus(state, text) {
  $('status').dataset.state = state;
  $('statusText').textContent = text;
}

let hintTimer = null;
function flashHint(text) {
  const hint = $('hint');
  hint.textContent = text;
  hint.classList.add('show');
  clearTimeout(hintTimer);
  hintTimer = setTimeout(() => hint.classList.remove('show'), 900);
}

/* ------------------------------------------------------------------ *
 * Outgoing stream — one packet per animation frame
 * ------------------------------------------------------------------ */

const pending = { mx: 0, my: 0, sx: 0, sy: 0 };
let frame = 0;

function schedule() {
  if (!frame) frame = requestAnimationFrame(flush);
}

function flush() {
  if (frame) { cancelAnimationFrame(frame); frame = 0; }
  if (pending.mx || pending.my) {
    send({ t: 'move', dx: round(pending.mx), dy: round(pending.my) });
    pending.mx = pending.my = 0;
  }
  if (pending.sx || pending.sy) {
    send({ t: 'scroll', dx: round(pending.sx), dy: round(pending.sy), p: 'change' });
    pending.sx = pending.sy = 0;
  }
}

const round = (n) => Math.round(n * 100) / 100;

/* ------------------------------------------------------------------ *
 * Trackpad
 * ------------------------------------------------------------------ */

const TAP_MS = 260;          // longer than this is a press, not a tap
const TAP_SLOP = 14;         // px of wander still counted as a tap
const LONG_PRESS_MS = 480;   // press-and-hold starts a drag
const MOVE_SLOP = 6;
const PINCH_SLOP = 26;
const SWIPE_DIST = 62;       // 3/4-finger swipe trigger

const pad = $('pad');
const touches = new Map();
let session = null;
let dragging = false;
let dragLock = false;
let longPress = null;
let momentum = null;
let lastTapAt = 0;
let lastTapPoint = { x: 0, y: 0 };

function centroid() {
  let x = 0, y = 0;
  for (const point of touches.values()) { x += point.x; y += point.y; }
  const n = touches.size || 1;
  return { x: x / n, y: y / n };
}

/** Widest distance between any two fingers — drives pinch. */
function spread() {
  const points = [...touches.values()];
  let widest = 0;
  for (let i = 0; i < points.length; i++) {
    for (let j = i + 1; j < points.length; j++) {
      widest = Math.max(widest, Math.hypot(points[i].x - points[j].x, points[i].y - points[j].y));
    }
  }
  return widest;
}

function resetBaseline() {
  const c = centroid();
  session.c = c;
  session.c0 = c;
  session.spread0 = session.spread = spread();
}

pad.addEventListener('touchstart', (event) => {
  event.preventDefault();
  stopMomentum();

  const wasEmpty = touches.size === 0;
  for (let i = 0; i < event.changedTouches.length; i++) {
    const touch = event.changedTouches[i];
    touches.set(touch.identifier, { x: touch.clientX, y: touch.clientY });
  }

  if (wasEmpty) {
    const now = performance.now();
    const c = centroid();
    session = {
      t0: now, fingers: 0, mode: 'idle', travel: 0,
      c, c0: c, spread0: 0, spread: 0,
      fired: false, scrolling: false,
      vx: 0, vy: 0, vt: now,
      // A second tap landing near the first arms tap-and-drag.
      tapDrag: now - lastTapAt < 330 &&
               Math.hypot(c.x - lastTapPoint.x, c.y - lastTapPoint.y) < 44,
    };
  }
  session.fingers = Math.max(session.fingers, touches.size);
  resetBaseline();

  clearTimeout(longPress);
  if (touches.size === 1) {
    longPress = setTimeout(() => {
      if (session && session.travel < 10 && !dragging) {
        beginDrag();
        flashHint('Drag');
      }
    }, LONG_PRESS_MS);
  }
  pad.classList.add('active');
}, { passive: false });

pad.addEventListener('touchmove', (event) => {
  event.preventDefault();
  if (!session) return;

  const previous = session.c;
  const previousSpread = session.spread;
  for (let i = 0; i < event.changedTouches.length; i++) {
    const touch = event.changedTouches[i];
    const point = touches.get(touch.identifier);
    if (point) { point.x = touch.clientX; point.y = touch.clientY; }
  }

  const c = centroid();
  const width = spread();
  const dx = c.x - previous.x;
  const dy = c.y - previous.y;
  session.c = c;
  session.spread = width;
  session.travel += Math.hypot(dx, dy);

  if (session.travel > 10) clearTimeout(longPress);

  switch (touches.size) {
    case 1: {
      if (session.tapDrag && !dragging && session.travel > MOVE_SLOP) beginDrag();
      pending.mx += dx;
      pending.my += dy;
      schedule();
      break;
    }
    case 2: {
      if (session.mode === 'idle') {
        const pinch = Math.abs(width - session.spread0);
        if (pinch > PINCH_SLOP && pinch > session.travel * 0.9) session.mode = 'zoom';
        else if (session.travel > MOVE_SLOP) session.mode = 'scroll';
      }
      if (session.mode === 'zoom') {
        const delta = (width - previousSpread) / 260;
        if (delta) {
          send({ t: 'zoom', d: round(delta) });
          flashHint(width > session.spread0 ? 'Zoom in' : 'Zoom out');
        }
      } else if (session.mode === 'scroll') {
        if (!session.scrolling) {
          session.scrolling = true;
          send({ t: 'scroll', dx: 0, dy: 0, p: 'begin' });
        }
        pending.sx += dx;
        pending.sy += dy;
        const now = performance.now();
        const dt = Math.max(1, now - session.vt);
        session.vt = now;
        session.vx = 0.6 * (dx / dt) + 0.4 * session.vx;
        session.vy = 0.6 * (dy / dt) + 0.4 * session.vy;
        schedule();
      }
      break;
    }
    default: {
      if (session.fired) break;
      // Thumb + three fingers pinching in opens Launchpad.
      if (touches.size >= 4 && session.spread0 - width > 90) {
        send({ t: 'gesture', g: 'launchpad' });
        session.fired = true;
        break;
      }
      const gx = c.x - session.c0.x;
      const gy = c.y - session.c0.y;
      if (Math.max(Math.abs(gx), Math.abs(gy)) < SWIPE_DIST) break;
      const vertical = Math.abs(gy) > Math.abs(gx);
      // Content follows the fingers: swipe left → the space on the right.
      const gesture = vertical
        ? (gy < 0 ? 'missionControl' : 'appExpose')
        : (gx < 0 ? 'spaceRight' : 'spaceLeft');
      send({ t: 'gesture', g: gesture });
      session.fired = true;
    }
  }
}, { passive: false });

function endTouch(event) {
  event.preventDefault();
  for (let i = 0; i < event.changedTouches.length; i++) {
    touches.delete(event.changedTouches[i].identifier);
  }
  // Fingers lifting one at a time: re-baseline so the rest don't jump the cursor.
  if (touches.size > 0) { if (session) resetBaseline(); return; }

  clearTimeout(longPress);
  pad.classList.remove('active');
  flush();

  const done = session;
  session = null;
  if (!done) return;

  if (done.scrolling) endScroll(done);
  if (dragging && !dragLock) endDrag();

  const isTap = performance.now() - done.t0 < TAP_MS && done.travel < TAP_SLOP;
  if (isTap && done.mode === 'idle' && !dragging) {
    if (done.fingers === 1 && settings.tapToClick) click('left', done.c);
    else if (done.fingers === 2 && settings.twoFingerRight) click('right', done.c);
    else if (done.fingers === 3) click('middle', done.c);
  }
  lastTapAt = performance.now();
  lastTapPoint = done.c;
}

pad.addEventListener('touchend', endTouch, { passive: false });
pad.addEventListener('touchcancel', endTouch, { passive: false });

function click(button, at) {
  send({ t: 'click', b: button });
  showFlash(at);
  flashHint(button === 'right' ? 'Right click' : button === 'middle' ? 'Middle click' : 'Click');
}

function beginDrag() {
  dragging = true;
  send({ t: 'down', b: 'left' });
}

function endDrag() {
  dragging = false;
  send({ t: 'up' });
}

/** Trackpad inertia: keep scrolling, decaying, after the fingers leave. */
function endScroll(done) {
  send({ t: 'scroll', dx: 0, dy: 0, p: 'end' });
  let vx = done.vx * 16;
  let vy = done.vy * 16;
  if (Math.hypot(vx, vy) < 4) {
    send({ t: 'scroll', dx: 0, dy: 0, p: 'momentumEnd' });
    return;
  }
  const step = () => {
    vx *= 0.93;
    vy *= 0.93;
    if (Math.hypot(vx, vy) < 0.7) {
      send({ t: 'scroll', dx: 0, dy: 0, p: 'momentumEnd' });
      momentum = null;
      return;
    }
    send({ t: 'scroll', dx: round(vx), dy: round(vy), p: 'momentum' });
    momentum = requestAnimationFrame(step);
  };
  momentum = requestAnimationFrame(step);
}

function stopMomentum() {
  if (!momentum) return;
  cancelAnimationFrame(momentum);
  momentum = null;
  send({ t: 'scroll', dx: 0, dy: 0, p: 'momentumEnd' });
}

function showFlash(at) {
  const flash = $('flash');
  const box = pad.getBoundingClientRect();
  flash.style.left = `${at.x - box.left}px`;
  flash.style.top = `${at.y - box.top}px`;
  flash.classList.remove('go');
  void flash.offsetWidth;
  flash.classList.add('go');
}

/* ------------------------------------------------------------------ *
 * Keys and modifiers
 * ------------------------------------------------------------------ */

const heldMods = new Set();

function syncMods() {
  document.querySelectorAll('[data-mod]').forEach((button) => {
    button.setAttribute('aria-pressed', String(heldMods.has(button.dataset.mod)));
  });
  send({ t: 'mods', keys: [...heldMods] });
}

document.querySelectorAll('[data-mod]').forEach((button) => {
  button.addEventListener('click', () => {
    const name = button.dataset.mod;
    if (heldMods.has(name)) heldMods.delete(name); else heldMods.add(name);
    syncMods();
  });
});

document.querySelectorAll('[data-key]').forEach((button) => {
  button.addEventListener('click', () => {
    send({ t: 'key', k: button.dataset.key, mods: [...heldMods] });
    // A chord fires once, like letting go of ⌘ after ⌘C.
    if (heldMods.size) { heldMods.clear(); syncMods(); }
  });
});

$('dragLock').addEventListener('click', (event) => {
  dragLock = !dragLock;
  event.currentTarget.setAttribute('aria-pressed', String(dragLock));
  if (dragLock) { beginDrag(); flashHint('Drag locked'); }
  else { endDrag(); flashHint('Drag released'); }
});

/* ------------------------------------------------------------------ *
 * Sheets
 * ------------------------------------------------------------------ */

const sheets = ['keyboardSheet', 'voiceSheet', 'settingsSheet'];

function openSheet(id) {
  sheets.forEach((name) => { $(name).hidden = name !== id; });
}
function closeSheets() {
  sheets.forEach((name) => { $(name).hidden = true; });
}
document.querySelectorAll('[data-close]').forEach((button) => {
  button.addEventListener('click', () => {
    closeSheets();
    composer.blur();
    voicebox.blur();
  });
});

$('openKeyboard').addEventListener('click', () => {
  openSheet('keyboardSheet');
  composer.focus();          // must stay inside the gesture to raise the keyboard
});
$('openVoice').addEventListener('click', () => {
  openSheet('voiceSheet');
  voicebox.focus();
});
$('openSettings').addEventListener('click', () => openSheet('settingsSheet'));

/* ------------------------------------------------------------------ *
 * Typing — live keystrokes, including dictation
 * ------------------------------------------------------------------ */

const composer = $('composer');
let typed = '';
let clearTimer = null;

composer.addEventListener('input', () => {
  if (!settings.live) return;
  const now = composer.value;

  // Diff against what we already sent: dictation rewrites words as it
  // refines them, and this turns that into backspaces plus new text.
  let shared = 0;
  while (shared < typed.length && shared < now.length && typed[shared] === now[shared]) shared++;
  const removed = Math.min(typed.length - shared, 120);
  for (let i = 0; i < removed; i++) send({ t: 'key', k: 'delete', mods: [] });
  const added = now.slice(shared);
  if (added) send({ t: 'text', s: added });
  typed = now;

  // Let the buffer go once talking stops, so it doesn't grow all session.
  clearTimeout(clearTimer);
  clearTimer = setTimeout(() => { composer.value = ''; typed = ''; }, 1600);
});

composer.addEventListener('keydown', (event) => {
  if (event.key === 'Enter') {
    event.preventDefault();
    send({ t: 'key', k: 'return', mods: [...heldMods] });
    composer.value = '';
    typed = '';
  } else if (event.key === 'Backspace' && composer.value === '') {
    event.preventDefault();
    send({ t: 'key', k: 'delete', mods: [] });
  }
});

$('toggleLive').addEventListener('click', (event) => {
  settings.live = !settings.live;
  event.currentTarget.setAttribute('aria-pressed', String(settings.live));
  event.currentTarget.textContent = settings.live ? 'Live' : 'Buffer';
  saveSettings();
});

const sendComposer = (withReturn) => {
  const text = composer.value;
  if (text && !settings.live) send({ t: 'text', s: text });
  if (withReturn) send({ t: 'key', k: 'return', mods: [] });
  composer.value = '';
  typed = '';
  flashHint(withReturn ? 'Sent + ⏎' : 'Sent');
};
$('composerSend').addEventListener('click', () => sendComposer(false));
$('composerSendReturn').addEventListener('click', () => sendComposer(true));

/* ------------------------------------------------------------------ *
 * Voice
 * ------------------------------------------------------------------ */

const voicebox = $('voicebox');
let autorunTimer = null;

function runVoice() {
  const phrase = voicebox.value.trim();
  if (!phrase) return;
  send({ t: 'voice', s: phrase });
  voicebox.value = '';
}

voicebox.addEventListener('input', () => {
  if (!settings.autorun) return;
  clearTimeout(autorunTimer);
  autorunTimer = setTimeout(runVoice, 1100);
});
voicebox.addEventListener('keydown', (event) => {
  if (event.key === 'Enter') { event.preventDefault(); clearTimeout(autorunTimer); runVoice(); }
});
$('voiceRun').addEventListener('click', () => { clearTimeout(autorunTimer); runVoice(); });
$('voiceClear').addEventListener('click', () => { voicebox.value = ''; voicebox.focus(); });
$('toggleAutorun').addEventListener('click', (event) => {
  settings.autorun = !settings.autorun;
  event.currentTarget.setAttribute('aria-pressed', String(settings.autorun));
  event.currentTarget.textContent = settings.autorun ? 'Auto' : 'Manual';
  saveSettings();
});
$('voiceExamples').addEventListener('click', (event) => {
  if (event.target.tagName !== 'BUTTON') return;
  voicebox.value = event.target.textContent;
  clearTimeout(autorunTimer);
  runVoice();
});

function logVoice(label) {
  if ($('voiceSheet').hidden) return;
  const list = $('voiceLog');
  const item = document.createElement('li');
  item.innerHTML = `<b>${label}</b>`;
  list.prepend(item);
  while (list.children.length > 8) list.lastChild.remove();
}

/* ------------------------------------------------------------------ *
 * Settings UI
 * ------------------------------------------------------------------ */

const sliders = [
  ['sens', 'sensValue'],
  ['accel', 'accelValue'],
  ['scrollSpeed', 'scrollValue'],
];
const switches = ['natural', 'tapToClick', 'twoFingerRight', 'awake'];

function paintSettings() {
  sliders.forEach(([key, label]) => {
    $(key).value = settings[key];
    $(label).textContent = Number(settings[key]).toFixed(1);
  });
  switches.forEach((key) => { $(key).checked = settings[key]; });
  $('toggleLive').setAttribute('aria-pressed', String(settings.live));
  $('toggleLive').textContent = settings.live ? 'Live' : 'Buffer';
  $('toggleAutorun').setAttribute('aria-pressed', String(settings.autorun));
  $('toggleAutorun').textContent = settings.autorun ? 'Auto' : 'Manual';
}

sliders.forEach(([key, label]) => {
  $(key).addEventListener('input', (event) => {
    settings[key] = Number(event.target.value);
    $(label).textContent = settings[key].toFixed(1);
    saveSettings();
    pushConfig();
  });
});
switches.forEach((key) => {
  $(key).addEventListener('change', (event) => {
    settings[key] = event.target.checked;
    saveSettings();
    pushConfig();
    if (key === 'awake') keepAwake();
  });
});
$('resetSettings').addEventListener('click', () => {
  settings = Object.assign({}, DEFAULTS);
  saveSettings();
  paintSettings();
  pushConfig();
});

/* ------------------------------------------------------------------ *
 * Screen wake lock (Safari 16.4+)
 * ------------------------------------------------------------------ */

let wakeLock = null;
async function keepAwake() {
  try {
    if (settings.awake && !wakeLock && 'wakeLock' in navigator) {
      wakeLock = await navigator.wakeLock.request('screen');
      wakeLock.addEventListener('release', () => { wakeLock = null; });
    } else if (!settings.awake && wakeLock) {
      await wakeLock.release();
      wakeLock = null;
    }
  } catch { wakeLock = null; }
}

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState !== 'visible') return;
  keepAwake();
  if (!ws || ws.readyState > WebSocket.OPEN) connect();
});

// Belt and braces: iOS likes to zoom or select on stray gestures.
document.addEventListener('gesturestart', (event) => event.preventDefault());
document.addEventListener('contextmenu', (event) => event.preventDefault());

paintSettings();
$('about').textContent = `Serving from ${location.host}`;
connect();
keepAwake();
