/* Needle Replica — Web Edition
   Unofficial clean-room web port of the macOS island app.
   All audio is synthesized live with WebAudio; no assets are loaded
   except weather data from MET Norway. Levels follower constants are
   ported from the decompiled original (see ../docs/REA-ANALYSIS.md). */
"use strict";
const $ = (s) => document.querySelector(s);
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
const fract = (x) => x - Math.floor(x);
const fmt = (s) => { s = Math.max(0, Math.floor(s || 0)); const m = Math.floor(s / 60); return m + ":" + String(s % 60).padStart(2, "0"); };
const store = {
  get(k, d) { try { const v = localStorage.getItem(k); return v ? JSON.parse(v) : d; } catch { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch {} }
};

/* ---------------- Demo tracks + synthesized audio ---------------- */
const TRACKS = [
  { title: "Midnight City", artist: "Neon Coast", album: "Midnight Reel", bpm: 112, root: 45, hue: 262, duration: 214 },
  { title: "Velvet Static", artist: "Mara Quinn", album: "Slow Electricity", bpm: 100, root: 41, hue: 28, duration: 187 },
  { title: "Paper Waves", artist: "June Harbor", album: "Origami Seas", bpm: 120, root: 48, hue: 160, duration: 231 }
];
const midiHz = (m) => 440 * Math.pow(2, (m - 69) / 12);

const AudioEngine = {
  ctx: null, master: null, analyser: null, noiseBuf: null,
  playing: false, trackIdx: 0, startedAt: 0, positionAtPause: 0,
  step: 0, nextStepTime: 0, schedTimer: null, beatTimes: [],
  track() { return TRACKS[this.trackIdx]; },
  ensure() {
    if (this.ctx) return;
    const AC = window.AudioContext || window.webkitAudioContext;
    this.ctx = new AC();
    this.master = this.ctx.createGain(); this.master.gain.value = 0.8;
    this.analyser = this.ctx.createAnalyser(); this.analyser.fftSize = 256;
    this.master.connect(this.analyser); this.analyser.connect(this.ctx.destination);
    const len = this.ctx.sampleRate;
    this.noiseBuf = this.ctx.createBuffer(1, len, this.ctx.sampleRate);
    const d = this.noiseBuf.getChannelData(0);
    for (let i = 0; i < len; i++) d[i] = Math.random() * 2 - 1;
  },
  elapsed() {
    if (!this.ctx) return this.positionAtPause;
    return this.positionAtPause + (this.playing ? this.ctx.currentTime - this.startedAt : 0);
  },
  play() {
    this.ensure();
    if (this.ctx.state === "suspended") this.ctx.resume();
    if (this.playing) return;
    this.playing = true;
    this.startedAt = this.ctx.currentTime;
    this.nextStepTime = this.ctx.currentTime + 0.06;
    this.step = 0;
    this.schedTimer = setInterval(() => this.schedule(), 90);
    UI.onPlayingChange();
  },
  pause() {
    if (!this.playing) return;
    this.positionAtPause = this.elapsed() % this.track().duration;
    this.playing = false;
    if (this.schedTimer) clearInterval(this.schedTimer);
    this.schedTimer = null;
    if (this.ctx) this.ctx.suspend();
    UI.onPlayingChange();
  },
  toggle() { this.playing ? this.pause() : this.play(); },
  changeTrack(dir) {
    const wasPlaying = this.playing;
    if (wasPlaying) this.pause();
    Diary.flush(true);
    this.positionAtPause = 0;
    this.trackIdx = (this.trackIdx + dir + TRACKS.length) % TRACKS.length;
    UI.onTrackChange();
    if (wasPlaying) this.play();
  },
  schedule() {
    const t = this.track();
    const stepDur = 60 / t.bpm / 2;
    while (this.nextStepTime < this.ctx.currentTime + 0.18) {
      this.playStep(this.step, this.nextStepTime);
      this.nextStepTime += stepDur;
      this.step++;
    }
  },
  playStep(step, when) {
    const t = this.track();
    const bar = Math.floor(step / 8), s = step % 8;
    const roots = [0, -4, 3, -2];
    const root = t.root + roots[bar % 4];
    if (s === 0 || s === 4) { this.kick(when); this.beatTimes.push(when); }
    if (s % 2 === 0) this.bass(when, midiHz(root), 60 / t.bpm);
    if (s % 2 === 1) this.hat(when, false);
    if (s === 7) this.hat(when, true);
    if (s === 0) this.pad(when, [0, 4, 7].map((iv) => midiHz(root + 12 + iv)), 60 / t.bpm * 8);
  },
  kick(when) {
    const c = this.ctx, o = c.createOscillator(), g = c.createGain();
    o.type = "sine";
    o.frequency.setValueAtTime(150, when);
    o.frequency.exponentialRampToValueAtTime(45, when + 0.12);
    g.gain.setValueAtTime(0.9, when);
    g.gain.exponentialRampToValueAtTime(0.001, when + 0.16);
    o.connect(g); g.connect(this.master); o.start(when); o.stop(when + 0.18);
  },
  bass(when, freq, dur) {
    const c = this.ctx, o = c.createOscillator(), g = c.createGain();
    o.type = "triangle"; o.frequency.value = freq;
    g.gain.setValueAtTime(0.34, when);
    g.gain.exponentialRampToValueAtTime(0.001, when + dur * 0.9);
    o.connect(g); g.connect(this.master); o.start(when); o.stop(when + dur);
  },
  hat(when, open) {
    const c = this.ctx, src = c.createBufferSource(); src.buffer = this.noiseBuf;
    const f = c.createBiquadFilter(); f.type = "highpass"; f.frequency.value = 6000;
    const g = c.createGain();
    g.gain.setValueAtTime(open ? 0.16 : 0.1, when);
    g.gain.exponentialRampToValueAtTime(0.001, when + (open ? 0.14 : 0.04));
    src.connect(f); f.connect(g); g.connect(this.master);
    src.start(when, Math.random() * 0.5); src.stop(when + 0.16);
  },
  pad(when, freqs, dur) {
    const c = this.ctx;
    for (const fr of freqs) {
      const o = c.createOscillator(), g = c.createGain();
      o.type = "triangle"; o.frequency.value = fr;
      g.gain.setValueAtTime(0.0001, when);
      g.gain.exponentialRampToValueAtTime(0.045, when + 0.5);
      g.gain.setValueAtTime(0.045, when + dur - 0.4);
      g.gain.exponentialRampToValueAtTime(0.001, when + dur);
      o.connect(g); g.connect(this.master); o.start(when); o.stop(when + dur + 0.05);
    }
  },
  bands() {
    if (!this.analyser || !this.playing) return { bass: 0, mid: 0, treble: 0 };
    const arr = new Uint8Array(this.analyser.frequencyBinCount);
    this.analyser.getByteFrequencyData(arr);
    const avg = (a, b) => { let s = 0; for (let i = a; i <= b; i++) s += arr[i]; return (arr.length ? s / (b - a + 1) : 0) / 255; };
    return { bass: avg(1, 2) * 1.3, mid: avg(3, 12) * 1.2, treble: avg(13, 40) * 1.1 };
  },
  setVolume(v) { if (this.master) this.master.gain.value = v; },
  async setOutput(id) { if (this.ctx && this.ctx.setSinkId) try { await this.ctx.setSinkId(id); } catch {} }
};

/* ---------------- Level follower (decompiled constants) ---------------- */
const Follower = {
  xb: 0, vb: 0, xm: 0, vm: 0, xt: 0, vt: 0, peak: 0, heardSm: 0, kickSm: 0, pulse: 0,
  out: { bass: 0, mid: 0, treble: 0, kick: 0, heard: 0 },
  san(v, mx) { return (isFinite(v) && v > 0) ? Math.min(v, mx) : 0; },
  follow(target, seconds, beatStrength = 0) {
    const tb = this.san(target.bass, 1.4), tm = this.san(target.mid, 1.4), tt = this.san(target.treble, 1.4);
    const heardPeak = this.san(Math.max(tb, tm, tt), 1.6);
    const steps = Math.max(1, Math.floor(seconds / (1 / 240)));
    const h = seconds / steps;
    const decay = Math.exp(-h / 0.035);
    for (let i = 0; i < steps; i++) {
      this.vb += h * ((tb - this.xb) * 174.0998 - 14.514157 * this.vb); this.xb += h * this.vb;
      this.vm += h * ((tm - this.xm) * 404.25894 - 28.952917 * this.vm); this.xm += h * this.vm;
      this.vt += h * ((tt - this.xt) * 986.96027 - 53.407074 * this.vt); this.xt += h * this.vt;
      this.peak *= decay;
      this.heardSm += (1 - decay) * (this.peak - this.heardSm);
    }
    this.peak = Math.max(this.peak, heardPeak);
    this.kickSm = Math.max(this.san(beatStrength, 1), this.kickSm * Math.exp(-seconds / 0.08));
    this.pulse = Math.max(Math.min(beatStrength * 0.5 + Math.pow(Math.max(this.xb - this.baseline() * 1.05, 0) * 2.4, 1.2), 1.3), this.pulse * Math.pow(0.9, seconds));
    const heardNorm = clamp((Math.max(tb, tm, tt) - 0.03) / 0.15, 0, 1);
    this.out = { bass: this.xb, mid: this.xm, treble: this.xt, kick: this.kickSm, heard: this.heardSm, heardNorm };
    return this.out;
  },
  _base: 0,
  baseline() { return this._base; },
  tickBaseline(dt) { this._base += Math.min(dt * 0.02, 1) * (this.xb - this._base); }
};

/* ---------------- Lyrics (WordClock port) ---------------- */
const LYRIC_LINES = [
  { time: 0, text: "City lights are humming in the midnight rain" },
  { time: 5, text: "Every window tells a story, every street a name" },
  { time: 10, text: "We were chasing summer through the violet haze" },
  { time: 15, text: "Counting every heartbeat in a hundred ways" },
  { time: 20, text: "If the morning finds us, let it find us dancing there" },
  { time: 25, text: "With the music still playing in the midnight air" }
];
const LYRICS_TOTAL = 30;
function makeWords(lines) {
  const out = []; let id = 0;
  lines.forEach((line, li) => {
    const end = li + 1 < lines.length ? lines[li + 1].time : line.time + 4;
    const ws = line.text.split(/\s+/).filter(Boolean);
    const weights = ws.map((w) => w.length + 1);
    const total = weights.reduce((a, b) => a + b, 0) || 1;
    let t = line.time;
    ws.forEach((w, wi) => {
      const dur = (end - line.time) * weights[wi] / total;
      out.push({ id: id++, line: li, text: w, start: t, end: t + dur });
      t += dur;
    });
  });
  return out;
}
const WORDS = makeWords(LYRIC_LINES);
function currentWordIndex(words, pos) {
  let lo = 0, hi = words.length;
  while (lo < hi) { const mid = (lo + hi) >> 1; if (words[mid].start <= pos) lo = mid + 1; else hi = mid; }
  return lo - 1;
}
function shown(i, words, pos) {
  if (i < 0 || i >= words.length) return 0;
  const w = words[i], idx = currentWordIndex(words, pos);
  if (i === idx) {
    if (i + 1 < words.length && words[i + 1].start - w.end <= 1.8) return 1;
    const p = clamp(((pos - w.end) - 0.7) / 0.35, 0, 1);
    return 1 - p;
  } else if (i > idx) {
    if (w.end - w.start <= 1.8) return 1;
    return clamp(((pos - w.start) + 0.45) / 0.3, 0, 1);
  } else {
    if (i === idx - 1 && w.end - w.start > 1.8) {
      const p = clamp(((pos - w.end) - 0.7) / 0.35, 0, 1);
      return 1 - p;
    }
    return 1;
  }
}

/* ---------------- Diary ---------------- */
const Diary = {
  entries: store.get("nr.diary", []),
  listened: 0,
  flush(force = false) {
    if (this.listened < 10 && !force) return;
    if (this.listened <= 0) return;
    const t = AudioEngine.track();
    this.entries.unshift({ title: t.title, artist: t.artist, source: "Web demo", date: Date.now(), seconds: Math.round(this.listened) });
    this.entries = this.entries.slice(0, 300);
    store.set("nr.diary", this.entries);
    this.listened = 0;
    UI.renderDiary();
  }
};

/* ---------------- UI ---------------- */
const PAGES = [
  ["player", "♪"], ["lyrics", "❝"], ["weather", "☁"], ["calendar", "▦"],
  ["timer", "◷"], ["tasks", "☰"], ["notes", "✎"], ["diary", "▤"],
  ["camera", "▣"], ["device", "♫"]
];
const UI = {
  page: "player", pinned: false, peekTimer: null, collapseTimer: null, hovered: false,
  init() {
    const bar = $("#tabbar");
    PAGES.forEach(([name, glyph]) => {
      const b = document.createElement("button");
      b.textContent = glyph; b.title = name; b.dataset.page = name;
      b.onclick = () => this.showPage(name);
      bar.appendChild(b);
    });
    const chev = document.createElement("button");
    chev.textContent = "⌄"; chev.title = "Collapse";
    chev.onclick = () => { this.pinned = false; this.setExpanded(false); };
    chev.style.marginLeft = "auto";
    bar.appendChild(chev);

    const island = $("#island");
    island.addEventListener("mouseenter", () => {
      this.hovered = true;
      if (this.collapseTimer) { clearTimeout(this.collapseTimer); this.collapseTimer = null; }
      if (!island.classList.contains("expanded") && !this.pinned) {
        this.peekTimer = setTimeout(() => { if (this.hovered) this.setExpanded(true); }, 120);
      }
    });
    island.addEventListener("mouseleave", () => {
      this.hovered = false;
      if (this.peekTimer) { clearTimeout(this.peekTimer); this.peekTimer = null; }
      if (!this.pinned) {
        this.collapseTimer = setTimeout(() => { if (!this.hovered) this.setExpanded(false); }, 250);
      }
    });
    island.addEventListener("click", (e) => {
      if (e.target.closest("#tabbar") || e.target.closest("button") || e.target.closest("input,select,textarea")) return;
      this.pinned = !island.classList.contains("expanded");
      this.setExpanded(this.pinned);
    });

    $("#btnPlay").onclick = () => AudioEngine.toggle();
    $("#btnNext").onclick = () => AudioEngine.changeTrack(1);
    $("#btnPrev").onclick = () => AudioEngine.changeTrack(-1);
    $("#btnShuffle").onclick = (e) => e.currentTarget.classList.toggle("off");
    $("#btnShuffle").classList.add("off");

    this.showPage("player");
    this.onTrackChange();
    Tasks.init(); Notes.init(); TimerUI.init(); CameraUI.init(); DeviceUI.init(); WeatherUI.init();
    Scenes.init();
    requestAnimationFrame((t) => this.loop(t));
  },
  setExpanded(on) {
    $("#island").classList.toggle("expanded", on);
    if (!on) this.pinned = false;
  },
  showPage(name) {
    this.page = name;
    document.querySelectorAll(".page").forEach((p) => p.classList.toggle("active", p.dataset.page === name));
    document.querySelectorAll("#tabbar button[data-page]").forEach((b) => b.classList.toggle("on", b.dataset.page === name));
    if (name === "weather") WeatherUI.refresh();
    if (name === "diary") this.renderDiary();
  },
  onTrackChange() {
    const t = AudioEngine.track();
    $("#pTitle").textContent = t.title;
    $("#pArtist").textContent = t.artist;
    $("#pAlbum").textContent = t.album + " · Web demo";
    $("#pillTitle").textContent = t.title;
    const art = $("#playerArt");
    art.style.background = `linear-gradient(135deg, hsl(${t.hue},70%,55%), hsl(${(t.hue + 70) % 360},75%,40%))`;
    $("#pillArt").style.display = "block";
    $("#pillArt").style.background = art.style.background;
    $("#lyricsBg").style.backgroundImage = art.style.backgroundImage;
    Diary.listened = 0;
    this.onPlayingChange();
  },
  onPlayingChange() {
    const playing = AudioEngine.playing;
    $("#btnPlay").textContent = playing ? "⏸" : "▶";
    $("#pillWave").classList.toggle("playing", playing);
  },
  lastTick: 0,
  loop(ts) {
    requestAnimationFrame((t) => this.loop(t));
    if (ts - this.lastTick < 33) return;
    const dt = Math.min((ts - this.lastTick) / 1000, 0.1);
    this.lastTick = ts;
    // Beat pulses scheduled by the sequencer.
    let beatStrength = 0;
    if (AudioEngine.ctx) {
      const now = AudioEngine.ctx.currentTime;
      while (AudioEngine.beatTimes.length && AudioEngine.beatTimes[0] <= now) { AudioEngine.beatTimes.shift(); beatStrength = 0.9; }
    }
    const bands = AudioEngine.bands();
    const out = Follower.follow(bands, dt, beatStrength);
    Follower.tickBaseline(dt);
    // Progress + diary (1s granularity via dt accumulation)
    const t = AudioEngine.track();
    let el = AudioEngine.elapsed();
    if (el >= t.duration) { AudioEngine.changeTrack(1); return; }
    if (AudioEngine.playing) { Diary.listened += dt; if (Diary.listened >= 60) Diary.flush(); }
    $("#pBar").style.width = (el / t.duration * 100) + "%";
    $("#pElapsed").textContent = fmt(el);
    $("#pDur").textContent = fmt(t.duration);
    // EQ bars
    const setEq = (id, v, mx) => { const el2 = $(id); if (el2) el2.style.setProperty("--h", (clamp(v / mx, 0, 1) * 100) + "%"); };
    setEq("#eqBass", out.bass, 1.4); setEq("#eqMid", out.mid, 1.4);
    setEq("#eqTreble", out.treble, 1.4); setEq("#eqKick", out.kick, 1);
    if (this.page === "lyrics") this.renderLyrics(el);
    TimerUI.tick(dt);
    Scenes.draw(dt);
  },
  renderLyrics(elapsed) {
    const pos = elapsed % LYRICS_TOTAL;
    const idx = currentWordIndex(WORDS, pos);
    const curLine = idx >= 0 ? WORDS[idx].line : 0;
    const style = $("#lyrStyle").value;
    const page = document.querySelector('.page[data-page="lyrics"]');
    page.classList.toggle("blurred", style === "blurred");
    $("#lyrPrev").textContent = curLine > 0 ? LYRIC_LINES[curLine - 1].text : "";
    $("#lyrNext").textContent = curLine + 1 < LYRIC_LINES.length ? LYRIC_LINES[curLine + 1].text : "";
    const lineWords = WORDS.filter((w) => w.line === curLine);
    const lineEl = $("#lyrLine");
    lineEl.className = style === "terminal" ? "term" : (style === "big" ? "big" : "");
    if (!lineWords.length) { lineEl.innerHTML = ""; return; }
    if (style === "big") {
      const cur = lineWords.find((w) => w.id === idx) || lineWords[0];
      lineEl.innerHTML = `<span class="cur">${escapeHtml(cur.text)}</span>`;
      return;
    }
    lineEl.innerHTML = lineWords.map((w) => {
      const sh = shown(w.id, WORDS, pos);
      const isCur = w.id === idx;
      let opacity = 0.3 + 0.7 * sh;
      let extra = "";
      if (style === "lens" && !isCur) { opacity = 0.15 + 0.35 * sh; extra = "filter:blur(1.6px);"; }
      if (style === "terminal") opacity = w.id <= idx ? 0.95 : 0.3;
      if (style === "wave") extra = `transform:translateY(${Math.sin(w.id * 0.9 + pos * 2.2) * 4}px);display:inline-block;`;
      const sparkle = style === "stars" ? `<span style="opacity:${(sh * (0.4 + 0.6 * Math.abs(Math.sin(pos * 3 + w.id)))).toFixed(2)}">✦</span>` : "";
      const weight = isCur ? "800" : "600";
      return `<span class="w${isCur ? " cur" : ""}" style="opacity:${opacity.toFixed(2)};font-weight:${weight};${extra}">${escapeHtml(w.text)}</span>${sparkle} `;
    }).join("");
  },
  renderDiary() {
    const today = Diary.entries.filter((e) => new Date(e.date).toDateString() === new Date().toDateString());
    $("#diaryToday").textContent = "Today: " + fmt(today.reduce((a, e) => a + e.seconds, 0)) + " listened";
    $("#diaryCount").textContent = Diary.entries.length + " plays recorded";
    $("#diaryList").innerHTML = Diary.entries.slice(0, 12).map((e) =>
      `<div class="dentry"><div><div>${escapeHtml(e.title)}</div><div class="dim2">${escapeHtml(e.artist)} · ${escapeHtml(e.source)}</div></div><span class="dt">${new Date(e.date).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })} · ${fmt(e.seconds)}</span></div>`).join("")
      || `<p class="dim">Play something for 10+ seconds and it will appear here.</p>`;
  }
};
function escapeHtml(s) { return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c])); }

/* ---------------- Weather (MET Norway) ---------------- */
const WeatherUI = {
  hours: [], days: [], showingDays: false,
  icon(sym) {
    const night = sym.includes("_night") || sym.includes("_polartwilight");
    const base = sym.split("_")[0];
    if (base.includes("thunder")) return "⚡";
    if (base.includes("sleet")) return "❄";
    if (base.includes("snow")) return "❄";
    if (base.includes("heavyrain")) return night ? "☔" : "☔";
    if (base.includes("rain") || base.includes("showers")) return night ? "☔" : "☂";
    if (base.includes("drizzle")) return "☂";
    if (base === "clearsky") {
      if (sym.includes("fair")) return night ? "☾" : "☀";
      if (sym.includes("partlycloudy")) return night ? "☾" : "⛅";
      if (sym.includes("fog")) return "☁";
      return night ? "✦" : "☀";
    }
    if (base.includes("fog")) return "☁";
    if (base === "fair") return night ? "☾" : "☀";
    if (base === "partlycloudy") return night ? "☾" : "⛅";
    return night ? "☾" : "☁";
  },
  async init() {
    document.querySelectorAll("#wSeg button").forEach((b) => b.onclick = () => {
      this.showingDays = b.dataset.v === "days";
      document.querySelectorAll("#wSeg button").forEach((x) => x.classList.toggle("on", x === b));
      this.render();
    });
    this.refresh();
  },
  async refresh() {
    if (this.hours.length) return;
    let lat = 37.323, lon = -122.032, place = "Near Cupertino (fallback)";
    try {
      const pos = await new Promise((res, rej) => {
        const to = setTimeout(() => rej(new Error("timeout")), 2500);
        navigator.geolocation.getCurrentPosition((p) => { clearTimeout(to); res(p); }, (e) => { clearTimeout(to); rej(e); }, { timeout: 2000 });
      });
      lat = pos.coords.latitude; lon = pos.coords.longitude; place = "Current location";
    } catch {}
    $("#wPlace").textContent = place;
    try {
      const res = await fetch(`https://api.met.no/weatherapi/locationforecast/2.0/compact?lat=${lat.toFixed(4)}&lon=${lon.toFixed(4)}`, { headers: { "User-Agent": "NeedleReplica-Web/1.0" } });
      const j = await res.json();
      const series = j.properties.timeseries || [];
      this.hours = series.slice(0, 24).map((s) => ({
        time: new Date(s.time),
        temp: s.data.instant.details.air_temperature,
        sym: (s.data.next_1_hours && s.data.next_1_hours.summary.symbol_code) || "clearsky_day"
      }));
      const byDay = {};
      series.slice(0, 240).forEach((s) => {
        const d = new Date(s.time); d.setHours(0, 0, 0, 0);
        const k = d.toISOString();
        (byDay[k] = byDay[k] || []).push({ temp: s.data.instant.details.air_temperature, sym: (s.data.next_1_hours && s.data.next_1_hours.summary.symbol_code) || "clearsky_day", date: d });
      });
      this.days = Object.values(byDay).slice(0, 10).map((es) => ({
        date: es[0].date,
        min: Math.min(...es.map((e) => e.temp)), max: Math.max(...es.map((e) => e.temp)),
        sym: es[Math.floor(es.length / 2)].sym
      }));
      this.render();
    } catch { $("#wPlace").textContent = "Weather unavailable"; }
  },
  render() {
    if (!this.hours.length) return;
    const cur = this.hours[0];
    $("#wIcon").textContent = this.icon(cur.sym);
    $("#wTemp").textContent = Math.round(cur.temp) + "°";
    const body = $("#wBody");
    if (this.showingDays) {
      const lo = Math.min(...this.days.map((d) => d.min)), hi = Math.max(...this.days.map((d) => d.max)) || 1;
      const rng = Math.max(hi - lo, 1);
      body.innerHTML = this.days.slice(0, 5).map((d) =>
        `<div class="wday"><span style="width:36px">${d.date.toLocaleDateString([], { weekday: "short" })}</span><span>${this.icon(d.sym)}</span><span class="dim2">${Math.round(d.min)}°</span><div class="bar"><i style="left:${(d.min - lo) / rng * 100}%;width:${Math.max((d.max - d.min) / rng * 100, 3)}%"></i></div><strong>${Math.round(d.max)}°</strong></div>`).join("");
    } else {
      const hs = this.hours.slice(1, 7);
      const temps = hs.map((h) => h.temp), lo = Math.min(...temps), rng = Math.max(Math.max(...temps) - lo, 1);
      body.innerHTML = hs.map((h) =>
        `<div class="whour"><span>${h.time.toLocaleTimeString([], { hour: "numeric" })}</span><span class="wi">${this.icon(h.sym)}</span><strong style="transform:translateY(${-((h.temp - lo) / rng) * 8}px)">${Math.round(h.temp)}°</strong></div>`).join("");
    }
  }
};

/* ---------------- Timer / Tasks / Notes / Camera / Device ---------------- */
const TimerUI = {
  endAt: 0, remaining: 300, running: false, preset: 5,
  init() {
    document.querySelectorAll(".tpreset").forEach((b) => b.onclick = () => {
      this.preset = +b.dataset.m;
      document.querySelectorAll(".tpreset").forEach((x) => x.classList.toggle("on", x === b));
      if (!this.running) { this.remaining = this.preset * 60; this.draw(); }
    });
    $("#tStart").onclick = () => {
      if (window.Notification && Notification.permission === "default") Notification.requestPermission().catch(() => {});
      if (this.remaining <= 0) this.remaining = this.preset * 60;
      this.endAt = performance.now() + this.remaining * 1000;
      this.running = true; this.draw();
    };
    $("#tPause").onclick = () => { this.running = false; this.draw(); };
    $("#tCancel").onclick = () => { this.running = false; this.remaining = this.preset * 60; this.draw(); };
    this.remaining = 300; this.draw();
  },
  tick(dt) {
    if (!this.running) return;
    this.remaining = Math.max(0, (this.endAt - performance.now()) / 1000);
    if (this.remaining <= 0) {
      this.running = false;
      try { const c = new (window.AudioContext || window.webkitAudioContext)(); const o = c.createOscillator(), g = c.createGain(); o.frequency.value = 880; g.gain.setValueAtTime(0.15, c.currentTime); g.gain.exponentialRampToValueAtTime(0.001, c.currentTime + 0.6); o.connect(g); g.connect(c.destination); o.start(); o.stop(c.currentTime + 0.65); } catch {}
      if (Notification.permission === "granted") new Notification("Timer done", { body: "Your timer finished." });
    }
    this.draw();
  },
  draw() {
    $("#tRemain").textContent = fmt(this.remaining);
    $("#tState").textContent = this.running ? "running" : (this.remaining < this.preset * 60 && this.remaining > 0 ? "paused" : "ready");
    const frac = this.preset ? clamp(1 - this.remaining / (this.preset * 60), 0, 1) : 0;
    $("#tRing").style.strokeDashoffset = (263.9 * frac).toFixed(1);
  }
};

const Tasks = {
  list: store.get("nr.tasks", []),
  init() {
    $("#taskAdd").onclick = () => this.add();
    $("#taskText").addEventListener("keydown", (e) => { if (e.key === "Enter") this.add(); });
    this.render();
  },
  add() {
    const inp = $("#taskText"), t = inp.value.trim();
    if (!t) return;
    this.list.push({ id: Date.now(), title: t, done: false });
    inp.value = ""; this.save();
  },
  save() { store.set("nr.tasks", this.list); this.render(); },
  render() {
    $("#taskList").innerHTML = this.list.length ? this.list.map((t) =>
      `<div class="task${t.done ? " done" : ""}"><button class="box" data-t="${t.id}">✓</button><span class="tt">${escapeHtml(t.title)}</span><button class="del" data-d="${t.id}">✕</button></div>`).join("")
      : `<p class="dim">No tasks yet — add one above. Stored in this browser only.</p>`;
    document.querySelectorAll(".task .box").forEach((b) => b.onclick = () => { const t = this.list.find((x) => x.id == b.dataset.t); if (t) { t.done = !t.done; this.save(); } });
    document.querySelectorAll(".task .del").forEach((b) => b.onclick = () => { this.list = this.list.filter((x) => x.id != b.dataset.d); this.save(); });
  }
};

const Notes = {
  init() {
    const ta = $("#noteText");
    ta.value = store.get("nr.note", "");
    ta.addEventListener("input", () => store.set("nr.note", ta.value));
  }
};

const CameraUI = {
  stream: null,
  init() { $("#camToggle").onclick = () => this.toggle(); },
  async toggle() {
    const btn = $("#camToggle"), vid = $("#camVideo");
    if (this.stream) {
      this.stream.getTracks().forEach((t) => t.stop());
      this.stream = null; vid.srcObject = null;
      $("#camOff").style.display = "flex"; btn.textContent = "Turn camera on";
      return;
    }
    try {
      this.stream = await navigator.mediaDevices.getUserMedia({ video: true });
      vid.srcObject = this.stream;
      $("#camOff").style.display = "none";
      btn.textContent = "Turn camera off";
    } catch { $("#camOff").textContent = "Camera unavailable or denied"; }
  }
};

const DeviceUI = {
  init() {
    $("#vol").oninput = (e) => AudioEngine.setVolume(e.target.value / 100);
    $("#bright").oninput = (e) => { document.body.style.filter = `brightness(${0.55 + e.target.value / 100 * 0.7})`; };
    $("#outDev").onchange = async (e) => { AudioEngine.ensure(); await AudioEngine.setOutput(e.target.value); };
    if (navigator.mediaDevices?.enumerateDevices) {
      navigator.mediaDevices.enumerateDevices().then((devs) => {
        const sel = $("#outDev");
        devs.filter((d) => d.kind === "audiooutput").forEach((d, i) => {
          const o = document.createElement("option");
          o.value = d.deviceId; o.textContent = d.label || ("Output " + (i + 1));
          sel.appendChild(o);
        });
      }).catch(() => {});
    }
  }
};

/* ---------------- Desktop scenes (canvas) ---------------- */
const Scenes = {
  kind: "turntable", angle: 0, flakes: [], rings: [],
  init() {
    const defs = [["turntable", "Turntable"], ["aurora", "Aurora"], ["snow", "Snow"], ["rain", "Rain"], ["ink", "Ink"], ["voxel", "Voxel"]];
    const bar = $("#sceneBar");
    defs.forEach(([k, label]) => {
      const b = document.createElement("button");
      b.textContent = label; b.dataset.kind = k;
      if (k === this.kind) b.classList.add("on");
      b.onclick = () => { this.kind = k; document.querySelectorAll("#sceneBar button").forEach((x) => x.classList.toggle("on", x.dataset.kind === k)); };
      bar.appendChild(b);
    });
    for (let i = 0; i < 160; i++) this.flakes.push({ x: Math.random(), y: Math.random(), s: 0.4 + Math.random() * 1.6, v: 0.02 + Math.random() * 0.05, ph: Math.random() * 6.28 });
    addEventListener("resize", () => this.resize());
    this.resize();
  },
  resize() {
    const c = $("#scene"); c.width = innerWidth; c.height = innerHeight;
  },
  draw(dt) {
    const c = $("#scene"), ctx = c.getContext("2d");
    const W = c.width, H = c.height;
    const out = Follower.out;
    this.angle += dt * (AudioEngine.playing ? 200 : 20) * Math.PI / 180;
    ctx.clearRect(0, 0, W, H);
    if (this.kind === "turntable") this.turntable(ctx, W, H, out);
    else if (this.kind === "aurora") this.aurora(ctx, W, H, out);
    else if (this.kind === "snow") this.snow(ctx, W, H, out, dt);
    else if (this.kind === "rain") this.rain(ctx, W, H, out, dt);
    else if (this.kind === "ink") this.ink(ctx, W, H, out, dt);
    else if (this.kind === "voxel") this.voxel(ctx, W, H, out);
  },
  turntable(ctx, W, H, out) {
    const g = ctx.createLinearGradient(0, 0, 0, H);
    g.addColorStop(0, "#20354f"); g.addColorStop(1, "#0a1420");
    ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    const cx = W - 300, cy = H - 280, R = 210;
    ctx.save(); ctx.translate(cx, cy); ctx.rotate(this.angle);
    ctx.beginPath(); ctx.arc(0, 0, R, 0, 7); ctx.fillStyle = "#0b0b0d"; ctx.fill();
    for (let r = R * 0.35; r < R; r += 16) { ctx.beginPath(); ctx.arc(0, 0, r, 0, 7); ctx.strokeStyle = "rgba(255,255,255,.07)"; ctx.stroke(); }
    const hue = AudioEngine.track().hue;
    const lg = ctx.createLinearGradient(-R, -R, R, R);
    lg.addColorStop(0, `hsl(${hue},70%,55%)`); lg.addColorStop(1, `hsl(${(hue + 70) % 360},75%,38%)`);
    ctx.beginPath(); ctx.arc(0, 0, 62, 0, 7); ctx.fillStyle = lg; ctx.fill();
    ctx.beginPath(); ctx.arc(0, 0, 7, 0, 7); ctx.fillStyle = "#000"; ctx.fill();
    ctx.restore();
    ctx.fillStyle = "rgba(255,255,255,.92)"; ctx.font = "600 20px -apple-system,sans-serif"; ctx.textAlign = "right";
    ctx.fillText(AudioEngine.track().title, W - 40, H - 52);
    ctx.font = "13px -apple-system,sans-serif"; ctx.fillStyle = "rgba(255,255,255,.55)";
    ctx.fillText(AudioEngine.track().artist, W - 40, H - 30);
  },
  aurora(ctx, W, H, out) {
    ctx.fillStyle = "#020409"; ctx.fillRect(0, 0, W, H);
    const bands = [
      { e: out.bass, c: "0,220,190", base: 0.34 }, { e: out.mid, c: "80,255,160", base: 0.46 }, { e: out.treble, c: "140,120,255", base: 0.58 }
    ];
    const t = performance.now() / 1000;
    for (const [bi, b] of bands.entries()) {
      ctx.beginPath();
      for (let s = 0; s <= 60; s++) {
        const fx = s / 60;
        const y = b.base * H + Math.sin(fx * 9 + t * (0.7 + bi * 0.3) + bi * 2) * (14 + b.e * 80);
        s === 0 ? ctx.moveTo(fx * W, y) : ctx.lineTo(fx * W, y);
      }
      ctx.strokeStyle = `rgba(${b.c},${0.25 + b.e * 0.5})`; ctx.lineWidth = 46 + b.e * 40; ctx.lineCap = "round"; ctx.stroke();
    }
    for (let i = 0; i < 70; i++) {
      ctx.fillStyle = `rgba(255,255,255,${0.15 + 0.4 * Math.abs(Math.sin(t * (1 + i % 5 * 0.3) + i)) * (0.4 + out.treble)})`;
      ctx.fillRect(fract(Math.sin(i * 127.1) * 43758.5) * W, fract(Math.sin(i * 311.7) * 12543.2) * H * 0.6, 2, 2);
    }
  },
  snow(ctx, W, H, out, dt) {
    const g = ctx.createLinearGradient(0, 0, 0, H);
    g.addColorStop(0, "#0a1a33"); g.addColorStop(1, "#05080f");
    ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    const mx = W * 0.78, my = H * 0.16;
    const mg = ctx.createRadialGradient(mx, my, 4, mx, my, 130);
    mg.addColorStop(0, "rgba(230,240,255,.85)"); mg.addColorStop(0.25, "rgba(180,205,255,.25)"); mg.addColorStop(1, "rgba(180,205,255,0)");
    ctx.fillStyle = mg; ctx.beginPath(); ctx.arc(mx, my, 130, 0, 7); ctx.fill();
    ctx.fillStyle = "#eef4ff"; ctx.beginPath(); ctx.arc(mx, my, 26, 0, 7); ctx.fill();
    ctx.fillStyle = "rgba(255,255,255,.9)";
    for (const p of this.flakes) {
      p.y += dt * p.v * (0.6 + out.mid * 0.6);
      if (p.y > 1) { p.y = 0; p.x = Math.random(); }
      const x = p.x * W + Math.sin(performance.now() / 1400 + p.ph) * (6 + out.mid * 30) + out.kick * 8;
      ctx.globalAlpha = 0.35 + 0.55 * fract(p.ph);
      ctx.beginPath(); ctx.arc(x, p.y * H, p.s * 1.6, 0, 7); ctx.fill();
    }
    ctx.globalAlpha = 1;
  },
  rain(ctx, W, H, out, dt) {
    const g = ctx.createLinearGradient(0, 0, 0, H);
    g.addColorStop(0, "#16202e"); g.addColorStop(1, "#070b12");
    ctx.fillStyle = g; ctx.fillRect(0, 0, W, H);
    ctx.strokeStyle = "rgba(190,215,255,.5)"; ctx.lineWidth = 1.4;
    const t = performance.now() / 1000;
    for (let i = 0; i < 110; i++) {
      const sx = fract(Math.sin(i * 78.233) * 12543.2) * W;
      const sy = fract(Math.sin(i * 3.7) * 24634.6 + t * (0.5 + fract(i * 0.37) * 0.7)) * H;
      const len = 10 + fract(i * 0.61) * 22 * (0.6 + out.bass);
      ctx.globalAlpha = 0.25 + 0.5 * fract(i * 0.83);
      ctx.beginPath(); ctx.moveTo(sx, sy); ctx.lineTo(sx - len * 0.18, sy + len); ctx.stroke();
    }
    ctx.globalAlpha = 1;
  },
  ink(ctx, W, H, out, dt) {
    ctx.fillStyle = "#05070d"; ctx.fillRect(0, 0, W, H);
    if (out.kick > 0.35 && (!this.lastKick || out.kick <= 0.35)) {
      this.rings.push({ x: Math.random() * W, y: H * (0.3 + Math.random() * 0.4), born: performance.now() / 1000, str: out.kick });
    }
    this.lastKick = out.kick;
    const now = performance.now() / 1000;
    this.rings = this.rings.filter((r) => now - r.born < 4);
    const cols = ["80,220,200", "140,110,255", "60,220,140", "230,110,200"];
    this.rings.forEach((r, i) => {
      const age = now - r.born, rad = 30 + age * 70 * (1 + r.str);
      const gr = ctx.createRadialGradient(r.x, r.y, 0, r.x, r.y, rad);
      gr.addColorStop(0, `rgba(${cols[i % 4]},${(1 - age / 4) * 0.5 * r.str})`);
      gr.addColorStop(1, `rgba(${cols[i % 4]},0)`);
      ctx.fillStyle = gr; ctx.beginPath(); ctx.arc(r.x, r.y, rad, 0, 7); ctx.fill();
    });
    ctx.strokeStyle = `rgba(120,230,200,${0.15 + out.mid * 0.3})`; ctx.lineWidth = 30; ctx.lineCap = "round";
    ctx.beginPath();
    for (let s = 0; s <= 40; s++) {
      const fx = s / 40, x = fx * W, y = H * 0.55 + Math.sin(fx * 9 + now * 0.5) * (14 + out.mid * 44);
      s === 0 ? ctx.moveTo(x, y) : ctx.lineTo(x, y);
    }
    ctx.stroke();
  },
  voxel(ctx, W, H, out) {
    ctx.fillStyle = "#04050c"; ctx.fillRect(0, 0, W, H);
    const cols = 16, rows = 10, cw = Math.min(W / cols, 110);
    const hue = AudioEngine.track().hue;
    for (let r = 0; r < rows; r++) {
      for (let c = 0; c < cols; c++) {
        const field = fract(Math.sin((c * 31 + r * 57) * 12.9898) * 43758.5453);
        const dc = c - cols / 2;
        const hgt = (0.15 + field * 0.9 * (0.6 + out.bass) + Math.exp(-(dc * dc) / 25) * out.kick * 1.8) * cw * 0.9;
        const ox = (c - r) * cw * 0.866 + W / 2, oy = H * 0.30 + (c + r) * cw * 0.5 - hgt;
        const tw = cw * 0.92, th = tw / 2;
        const shade = (f) => `hsla(${hue},45%,${22 + f * 38}%,1)`;
        ctx.fillStyle = shade(0.4 + field * 0.3);
        ctx.beginPath();
        ctx.moveTo(ox, oy - th); ctx.lineTo(ox + tw / 2, oy - th / 2); ctx.lineTo(ox, oy); ctx.lineTo(ox - tw / 2, oy - th / 2); ctx.closePath(); ctx.fill();
        ctx.fillStyle = shade(0.25);
        ctx.beginPath();
        ctx.moveTo(ox - tw / 2, oy - th / 2); ctx.lineTo(ox, oy); ctx.lineTo(ox, oy + hgt); ctx.lineTo(ox - tw / 2, oy - th / 2 + hgt); ctx.closePath(); ctx.fill();
        ctx.fillStyle = shade(0.55);
        ctx.beginPath();
        ctx.moveTo(ox, oy); ctx.lineTo(ox + tw / 2, oy - th / 2); ctx.lineTo(ox + tw / 2, oy - th / 2 + hgt); ctx.lineTo(ox, oy + hgt); ctx.closePath(); ctx.fill();
      }
    }
  }
};

addEventListener("DOMContentLoaded", () => UI.init());
if ("serviceWorker" in navigator) {
  addEventListener("load", () => navigator.serviceWorker.register("sw.js").catch(() => {}));
}
