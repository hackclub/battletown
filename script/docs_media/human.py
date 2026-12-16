"""Human-looking pointer, scrolling and typing for Playwright screen recordings (sync API), plus a 60 Hz CDP screencast recorder.

Used by every docs recording:

    h = Human(pg, start=(470, 60), seed=7)      # pointer rests at a plausible spot, inside the frame
    rec = Recorder(pg, 700, 900); rec.start()
    h.click(pg.locator("textarea"), lower=True) # two overlapping strokes (sigma-lognormal), Fitts time, press with a slip, release
    h.type("some text")                         # log-normal gaps, rhythm (the cursor hides while typing)
    h.paste("https://github.com/...")           # the whole value at once
    h.scroll_to(pg.locator("#x"))               # wheel bursts
    rec.stop(); rec.encode("out.mp4", fps=60)

Typos are OFF by default (Armand does not want typos in recordings); Human(typos=2) turns the typo-and-fix behavior on.
All waiting goes through page.wait_for_timeout so Playwright keeps delivering events (screencast frames) while the script sleeps.
"""
import base64
import json
import math
import random
import subprocess
import time
from pathlib import Path

FFMPEG = "/opt/homebrew/bin/ffmpeg"

# The macOS system cursors themselves (NSCursor.arrow, .pointingHand, .iBeam), exported by script/docs_media/export_cursors.swift to
# script/docs_media/cursors/*.png (2x) with their hot spots. They are embedded as data: URIs and drawn at their natural point size, placed by
# hot spot, on an overlay that follows the real mouse. The cursor follows getComputedStyle(elementFromPoint).cursor, like a real one.
CURSOR_DIR = Path(__file__).resolve().parent / "cursors"
CURSORS = {  # name: (png, width pt, height pt, hot spot x pt, hot spot y pt), from export_cursors.swift
    "arrow": ("arrow.png", 28, 40, 4, 2),
    "hand": ("pointingHand.png", 32, 32, 12, 8),
    "text": ("iBeam.png", 23, 22, 7.5, 12),
}


def _cursor_js():
    shapes = {k: ["data:image/png;base64," + base64.b64encode((CURSOR_DIR / f).read_bytes()).decode(), w, h, hx, hy] for k, (f, w, h, hx, hy) in CURSORS.items()}
    return "(() => {\n  const SHAPES = " + json.dumps(shapes) + ";\n" + r"""  const el = document.createElement('div');
  el.id = '__docs_pointer';
  el.style.cssText = 'position:fixed;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none;display:none';
  const img = document.createElement('img');
  img.style.cssText = 'position:absolute;display:block;max-width:none;max-height:none;pointer-events:none';
  el.appendChild(img);
  let shape = '', state = 'hidden';
  window.__cursorLog = [];  // [epoch ms, shape or 'hidden'] whenever the cursor's look changes, for compositing it in post (see Recorder.encode)
  const stamp = () => performance.timeOrigin + performance.now();
  window.__docsHideCursor = () => { el.style.display = 'none'; state = 'hidden'; window.__cursorLog.push([stamp(), 'hidden']); };
  const kind = (x, y) => {
    const t = document.elementFromPoint(x, y);
    if (!t) return 'arrow';
    const c = getComputedStyle(t).cursor;
    if (c === 'pointer') return 'hand';
    if (c === 'text') return 'text';
    if (c !== 'auto' && c !== 'default') return 'arrow';
    if (t.closest('textarea, input:not([type=checkbox]):not([type=radio]):not([type=file]):not([type=submit]):not([type=button]), [contenteditable=true]')) return 'text';
    if (t.closest('a[href], button:not([disabled]), summary, label, select, input[type=checkbox], input[type=radio], [role=button]')) return 'hand';
    return 'arrow';
  };
  const set = k => { if (k === shape) return; shape = k; const [src, w, h, hx, hy] = SHAPES[k]; img.src = src; img.style.width = w + 'px'; img.style.height = h + 'px'; img.style.left = -hx + 'px'; img.style.top = -hy + 'px'; };
  const add = () => document.documentElement.appendChild(el);
  (document.documentElement ? add() : document.addEventListener('DOMContentLoaded', add));
  document.addEventListener('mousemove', e => { const k = kind(e.clientX, e.clientY); set(k); if (state !== k) { state = k; window.__cursorLog.push([stamp(), k]); } el.style.display = window.__docsOverlay === false ? 'none' : 'block'; el.style.transform = 'translate(' + e.clientX + 'px,' + e.clientY + 'px)'; }, true);
})();"""


CURSOR_JS = _cursor_js()

QWERTY = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
COMMON = {"th", "he", "in", "er", "an", "re", "on", "at", "en", "nd", "ti", "es", "or", "te", "of", "ed", "is", "it", "al", "ar", "st", "to", "nt", "ng", "ou", "ha", "se", "ve", "me"}


def neighbours(ch):
    low = ch.lower()
    for r, row in enumerate(QWERTY):
        i = row.find(low)
        if i >= 0:
            out = [row[j] for j in (i - 1, i + 1) if 0 <= j < len(row)]
            return [o.upper() if ch.isupper() else o for o in out]
    return []


class Human:
    def __init__(self, pg, start=(470.0, 70.0), seed=7, hz=120, fitts=(130, 105), min_ms_per_px=1.68, g_max=1.0, ang_sd=0.6, ang_max=1.1, bow_range=(0.01, 0.025),
                 key_median=38, key_clamp=(18, 110), space_pause=(60, 120), comma_pause=(120, 220), typos=0, thinking=False, composite=False):
        """Pointer model (2026-12-16): the sigma-lognormal, two-submovement model of aimed hand movement. Move time MT = a + b*log2(D/W+1), a=130 ms,
        b=105 ms, x random 0.88-1.12 (W = the target's smaller side, 12-200 px), never below `min_ms_per_px` ms per pixel of distance (about 1.6, so
        the peak speed stays near 2,300 px/s: a lognormal stroke peaks at about 2.8 x its length / its duration, and a 330+ px move onto a wide box
        would otherwise be faster than a hand). Samples go out at `hz` (120). Typing: median 38 ms a key (clamp 18-110), short pauses only.
        `typos` (default 0 = OFF; Armand does not want typos in recordings) sets how many typos are made and fixed per type() call; `thinking`
        (default False) adds long pauses at commas."""
        self.fitts, self.min_ms_per_px = fitts, min_ms_per_px
        self.g_max, self.ang_sd, self.ang_max, self.bow_range = g_max, ang_sd, ang_max, bow_range
        self.key_median, self.key_clamp, self.space_pause, self.comma_pause = key_median, key_clamp, space_pause, comma_pause
        self.typos, self.thinking = typos, thinking
        self.pg = pg
        self.r = random.Random(seed)
        self.hz = hz
        self.x, self.y = start
        self.keys_pending = False  # the hand is coming back from the keyboard: wait a little longer before the next move
        self.log = []  # (epoch seconds, x, y) for every pointer position sent
        self.moves = []  # one dict per aimed move: start/end time, start point, aim point, samples
        if composite:
            pg.evaluate("window.__docsOverlay = false")  # no overlay in the page: the cursor is composited in post, at the full frame rate
        pg.mouse.move(self.x, self.y)
        self.log.append((time.time(), self.x, self.y))

    # ---- time -----------------------------------------------------------------------------------------------------------------------------
    def sleep(self, ms):
        if ms > 0:
            self.pg.wait_for_timeout(ms)

    def rest(self, lo=300, hi=800):
        self.sleep(self.r.uniform(lo, hi))

    # ---- pointer --------------------------------------------------------------------------------------------------------------------------
    def _aim(self, box, lower=False):
        """A random point in the middle 50 percent of the box (its lower half for a big text box, so the pointer is not on the text)."""
        w, h = box["width"], box["height"]
        y = self.r.uniform(0.55, 0.8) if lower else self.r.uniform(0.25, 0.75)
        fx = (0.4, 0.6) if w > 300 else (0.25, 0.75)  # a very wide box: the middle 20 percent, so the moves stay a hand's length
        return box["x"] + w * self.r.uniform(*fx), box["y"] + h * y

    @staticmethod
    def _stroke(tau, T, sigma):
        """Progress 0..1 of one stroke along its own line: a lognormal cumulative curve s = Phi((ln tau - mu)/sigma), with mu chosen so the stroke
        reaches 99 percent of its distance at its own duration T (then scaled to end at exactly 1). Fast start, slow finish."""
        if tau <= 0:
            return 0.0
        if tau >= T:
            return 1.0
        mu = math.log(T) - 2.326 * sigma
        phi = lambda z: 0.5 * (1 + math.erf(z / math.sqrt(2)))
        return phi((math.log(tau) - mu) / sigma) / phi(2.326)

    def move_to(self, box, lower=False):
        """Aim at a box with a primary stroke (usually a little short, a hair off line, with a slight bow) and an overlapping corrective stroke
        that finishes the job. No Bezier arc, no tremor. Waits 140-300 ms first (220-380 after typing or pasting)."""
        self.sleep(self.r.uniform(220, 380) if self.keys_pending else self.r.uniform(140, 300))
        self.keys_pending = False
        tx, ty = self._aim(box, lower)
        p0 = (self.x, self.y)
        vx, vy = tx - p0[0], ty - p0[1]
        D = math.hypot(vx, vy)
        if D < 1:
            return
        W = max(12, min(200, min(box["width"], box["height"])))
        a, b = self.fitts
        MT = (a + b * math.log2(D / W + 1)) * self.r.uniform(0.88, 1.12) / 1000
        MT = max(MT, self.min_ms_per_px * D / 1000 * self.r.uniform(1.0, 1.02), 0.3)
        # primary stroke: covers g of the distance (usually short), direction off by a couple of degrees
        g = min(self.g_max, max(0.85, self.r.gauss(0.94, 0.04)))
        ang = math.radians(max(-self.ang_max, min(self.ang_max, self.r.gauss(0, self.ang_sd))))
        c, sn = math.cos(ang), math.sin(ang)
        px, py = (vx * c - vy * sn) * g, (vx * sn + vy * c) * g
        # corrective stroke: from where the primary would end to the real aim point
        qx, qy = tx - (p0[0] + px), ty - (p0[1] + py)
        T1 = 0.72 * MT
        t0c = self.r.uniform(0.55, 0.68) * MT
        Tc = MT - t0c
        sig1, sig2 = self.r.uniform(0.33, 0.35), self.r.uniform(0.33, 0.48)
        plen = math.hypot(px, py)
        nx, ny = -py / plen, px / plen
        bow = self.r.uniform(*self.bow_range) * D * (-1 if ang > 0 else 1)  # the bow leans against the aiming error, so the two never add up
        t_epoch = time.time()
        t0 = time.perf_counter()
        tick = 1.0 / self.hz
        k = 1
        samples = []
        while True:
            now = time.perf_counter() - t0
            if now >= MT:
                break
            s1 = self._stroke(now, T1, sig1)
            s2 = self._stroke(now - t0c, Tc, sig2)
            x = p0[0] + px * s1 + qx * s2 + nx * bow * math.sin(math.pi * s1)
            y = p0[1] + py * s1 + qy * s2 + ny * bow * math.sin(math.pi * s1)
            self.pg.mouse.move(x, y)
            self.log.append((t_epoch + now, x, y))
            samples.append((round(now, 4), round(x, 2), round(y, 2)))
            self.x, self.y = x, y
            nxt = k * tick - (time.perf_counter() - t0)
            k += 1
            if nxt > 0:
                self.pg.wait_for_timeout(nxt * 1000)
        self.pg.mouse.move(tx, ty)
        self.log.append((t_epoch + MT, tx, ty))
        samples.append((round(MT, 4), round(tx, 2), round(ty, 2)))
        self.x, self.y = tx, ty
        self.moves.append(dict(t_start=t_epoch, MT=MT, p0=p0, aim=(tx, ty), D=D, samples=samples))

    def click(self, loc, lower=False):
        """Move onto the element, wait 70-150 ms, press, slip 0.5-1.5 px while the button is down, release after 50-90 ms."""
        self.move_to(loc.bounding_box(), lower)
        self.sleep(self.r.uniform(70, 150))
        self.pg.mouse.down()
        hold = self.r.uniform(50, 90)
        self.sleep(hold * 0.3)
        ang, dist = self.r.uniform(0, 6.283), self.r.uniform(0.5, 1.5)
        sx, sy = self.x + dist * math.cos(ang), self.y + dist * math.sin(ang)
        self.pg.mouse.move(sx, sy)
        self.log.append((time.time(), sx, sy))
        self.x, self.y = sx, sy
        self.sleep(hold * 0.7)
        self.pg.mouse.up()

    def _hide_cursor(self):
        """macOS hides the mouse cursor while you type in a text field; the next pointer move shows it again where it was left."""
        self.pg.evaluate("window.__docsHideCursor && window.__docsHideCursor()")

    # ---- scrolling ------------------------------------------------------------------------------------------------------------------------
    def scroll_by(self, dy):
        """Wheel bursts of 40 to 100 px notches, easing out, with a read pause after each burst."""
        sign = 1 if dy > 0 else -1
        left = abs(dy)
        while left > 8:
            n = self.r.randint(3, 6)
            for k in range(n):
                notch = min(left, self.r.uniform(40, 100) * (1 - 0.5 * k / n))
                self.pg.mouse.wheel(0, sign * notch)
                left -= notch
                if left <= 8:
                    break
                self.sleep(self.r.uniform(12, 30) * (1 + k / n))
            self.sleep(self.r.uniform(200, 500))

    def scroll_to(self, loc, top=110, bottom=790):
        b = loc.bounding_box()
        if b["y"] + b["height"] > bottom:
            self.scroll_by(b["y"] + b["height"] - bottom + 40)
        elif b["y"] < top:
            self.scroll_by(b["y"] - top - 40)

    # ---- keyboard -------------------------------------------------------------------------------------------------------------------------
    def _gap(self, prev, ch, wordf):
        g = self.key_median * math.exp(0.33 * self.r.gauss(0, 1)) * wordf
        if prev and (prev + ch).lower() in COMMON:
            g *= 0.75
        if ch.isupper() or (not ch.isalnum() and ch != " "):
            g += self.r.uniform(10, 30)
        return max(self.key_clamp[0], min(self.key_clamp[1], g))

    def _plan(self, text, typos):
        """A list of ('k', char) and ('b', None) keystrokes that ends with exactly `text`."""
        idx = [i for i in range(2, len(text) - 6) if text[i].isalpha() and text[i - 1].isalpha() and text[i + 1].isalpha()]
        spots = []
        self.r.shuffle(idx)
        for i in idx:
            if len(spots) < typos and all(abs(i - s_) > 14 for s_ in spots):
                spots.append(i)
        plan = []
        i = 0
        while i < len(text):
            if i in spots:
                if self.r.random() < 0.5 and neighbours(text[i]):
                    wrong = [("k", self.r.choice(neighbours(text[i])))]
                    done = 1
                else:
                    wrong = [("k", text[i + 1]), ("k", text[i])]
                    done = 2
                plan += wrong
                extra = self.r.randint(1, 3)
                tail = text[i + done:i + done + extra]
                plan += [("k", c) for c in tail]
                plan.append(("notice", None))
                plan += [("b", None)] * (len(wrong) + len(tail))
                plan += [("k", c) for c in text[i:i + done + len(tail)]]
                i += done + len(tail)
            else:
                plan.append(("k", text[i]))
                i += 1
        return plan

    def type(self, text, typos=None):
        """Type one key at a time on an absolute schedule (so the key rate holds whatever each call costs). No typos unless `typos` (or the
        constructor's) is above 0. Returns (characters, seconds) for the rate."""
        typos = self.typos if typos is None else typos
        self._hide_cursor()
        plan = self._plan(text, typos) if typos else [("k", c) for c in text]
        thinks = self.r.choice((1, 2)) if self.thinking else 0
        wordf, prev, wordlen = 1.0, "", 0
        t0 = time.perf_counter()
        due = 0.0
        for kind, ch in plan:
            if kind == "notice":
                due += self.r.uniform(150, 350) / 1000
                continue
            if kind == "b":
                self.pg.keyboard.press("Backspace")
                due += self.r.uniform(60, 110) / 1000
                self.sleep(due * 1000 - (time.perf_counter() - t0) * 1000)
                continue
            self.pg.keyboard.type(ch)
            gap = self._gap(prev, ch, wordf)
            if ch == " ":
                wordf = math.exp(0.22 * self.r.gauss(0, 1))
                if wordlen >= 6 and self.r.random() < 0.5:
                    gap += self.r.uniform(*self.space_pause)
                wordlen = 0
            elif ch.isalpha():
                wordlen += 1
            if ch in ",.":
                gap += self.r.uniform(*self.comma_pause)
            if thinks and ch == ",":
                gap += self.r.uniform(500, 900)
                thinks -= 1
            prev = ch
            due += gap / 1000
            self.sleep(due * 1000 - (time.perf_counter() - t0) * 1000)
        self.keys_pending = True
        return len(text), time.perf_counter() - t0

    def paste(self, text):
        """Cmd+V style: a short pause, then the whole value at once."""
        self._hide_cursor()
        self.sleep(self.r.uniform(80, 160))
        self.pg.keyboard.insert_text(text)
        self.keys_pending = True


class Recorder:
    """60 Hz-capable recording through the Chrome DevTools screencast (Playwright's own video is capped at 25 fps).
    Frames are saved with their timestamps and encoded at a constant frame rate; nothing is sped up."""

    def __init__(self, pg, w, h, folder="tmp/docs_media/frames"):
        self.pg, self.w, self.h = pg, w, h
        self.dir = Path(folder)
        self.frames = []
        self.cdp = pg.context.new_cdp_session(pg)

    def start(self):
        for f in self.dir.glob("*.jpg"):
            f.unlink()
        self.dir.mkdir(parents=True, exist_ok=True)

        def on_frame(p):
            i = len(self.frames)
            path = self.dir / f"f{i:05d}.jpg"
            path.write_bytes(base64.b64decode(p["data"]))
            self.frames.append((p["metadata"]["timestamp"], path))
            self.cdp.send("Page.screencastFrameAck", {"sessionId": p["sessionId"]})

        self.cdp.on("Page.screencastFrame", on_frame)
        self.cdp.send("Page.startScreencast", {"format": "jpeg", "quality": 95, "maxWidth": self.w, "maxHeight": self.h, "everyNthFrame": 1})

    def stop(self):
        self.pg.wait_for_timeout(200)
        self.cdp.send("Page.stopScreencast")

    def encode(self, out, fps=60, crf=24, hold_end=0.6):
        lst = self.dir / "list.txt"
        lines = []
        for k, (ts, path) in enumerate(self.frames):
            d = (self.frames[k + 1][0] - ts) if k + 1 < len(self.frames) else hold_end
            lines.append(f"file '{path.resolve()}'\nduration {max(d, 0.001):.4f}")
        lines.append(f"file '{self.frames[-1][1].resolve()}'")
        lst.write_text("\n".join(lines))
        subprocess.run([FFMPEG, "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", str(lst), "-an", "-vf",
                        f"fps={fps},scale=trunc(iw/2)*2:trunc(ih/2)*2:in_range=full:out_range=tv,format=yuv420p", "-color_range", "tv", "-c:v", "libx264", "-crf", str(crf), "-preset", "slow",
                        "-movflags", "+faststart", "-r", str(fps), str(out)], check=True)
        return len(self.frames)


    def encode_with_cursor(self, out, human, cursor_log, fps=60, crf=22, hold_end=0.8, work="tmp/docs_media/cframes"):
        """Like a screen recorder: the page frames come from the screencast (as fast as the browser delivers them); the real macOS cursor image is
        composited on every output frame at `fps` from the logged pointer positions (120 Hz, interpolated) and the page's cursor-shape log
        (arrow, pointing hand, I-beam, hidden while typing). The pointer is therefore smooth even where the page itself is not changing."""
        import bisect
        from PIL import Image
        wd = Path(work)
        wd.mkdir(parents=True, exist_ok=True)
        for f in wd.glob("*.png"):
            f.unlink()
        sprites = {}
        for k, (f, w, h, hx, hy) in CURSORS.items():
            sprites[k] = (Image.open(CURSOR_DIR / f).convert("RGBA").resize((round(w), round(h)), Image.LANCZOS), hx, hy)
        ts = [t for t, _ in self.frames]
        pl = sorted(human.log)
        pt = [t for t, _, _ in pl]
        cl = sorted((ms / 1000.0, st) for ms, st in cursor_log)
        ct = [t for t, _ in cl]
        t0, t_end = ts[0], ts[-1] + hold_end
        n = int((t_end - t0) * fps)
        cache = {}
        for i in range(n):
            t = t0 + i / fps
            fi = max(0, bisect.bisect_right(ts, t) - 1)
            if fi not in cache:
                cache = {fi: Image.open(self.frames[fi][1]).convert("RGB")}
            im = cache[fi].copy()
            j = bisect.bisect_right(ct, t) - 1
            shape = cl[j][1] if j >= 0 else "arrow"
            if shape != "hidden":
                k = bisect.bisect_right(pt, t) - 1
                if k < 0:
                    x, y = pl[0][1], pl[0][2]
                elif k + 1 >= len(pl):
                    x, y = pl[k][1], pl[k][2]
                else:
                    a, b = pl[k], pl[k + 1]
                    f = (t - a[0]) / max(b[0] - a[0], 1e-6)
                    x, y = a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f
                spr, hx, hy = sprites[shape]
                im.paste(spr, (round(x - hx), round(y - hy)), spr)
            im.save(wd / f"{i:05d}.png")
        subprocess.run([FFMPEG, "-y", "-loglevel", "error", "-framerate", str(fps), "-i", str(wd / "%05d.png"), "-an", "-vf",
                        "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p", "-c:v", "libx264", "-crf", str(crf), "-preset", "slow",
                        "-movflags", "+faststart", "-r", str(fps), str(out)], check=True)
        return n


def max_pointer_jump(log, t_start, t_end, fps=30):
    """Largest pointer displacement (px) between consecutive output frames, from the logged positions (interpolated)."""
    def at(t):
        lo = None
        for rec in log:
            if rec[0] <= t:
                lo = rec
            else:
                return (lo[1], lo[2]) if lo is None else (lo[1] + (rec[1] - lo[1]) * ((t - lo[0]) / max(rec[0] - lo[0], 1e-6)), lo[2] + (rec[2] - lo[2]) * ((t - lo[0]) / max(rec[0] - lo[0], 1e-6)))
        return (log[-1][1], log[-1][2])
    worst, t, prev = 0.0, t_start, None
    while t < t_end:
        p = at(t)
        if prev:
            worst = max(worst, math.hypot(p[0] - prev[0], p[1] - prev[1]))
        prev, t = p, t + 1.0 / fps
    return worst
