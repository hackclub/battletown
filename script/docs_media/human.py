"""Human-looking pointer, scrolling and typing for Playwright screen recordings (sync API), plus a 60 Hz CDP screencast recorder.

Used by every docs recording:

    h = Human(pg, start=(470, 60), seed=7)      # pointer rests at a plausible spot, inside the frame
    rec = Recorder(pg, 700, 900); rec.start()
    h.click(pg.locator("textarea"))             # Bezier arc, minimum-jerk speed, Fitts time, overshoot, dwell, press, release
    h.rest_off(pg.locator("textarea"))          # pointer moves aside while typing
    h.type("some text")                         # log-normal gaps, rhythm, typos that get corrected
    h.paste("https://github.com/...")           # the whole value at once
    h.scroll_to(pg.locator("#x"))               # wheel bursts
    rec.stop(); rec.encode("out.mp4", fps=30)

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
  let shape = '';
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
  document.addEventListener('mousemove', e => { set(kind(e.clientX, e.clientY)); el.style.display = 'block'; el.style.transform = 'translate(' + e.clientX + 'px,' + e.clientY + 'px)'; }, true);
})();"""


CURSOR_JS = _cursor_js()

QWERTY = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
COMMON = {"th", "he", "in", "er", "an", "re", "on", "at", "en", "nd", "ti", "es", "or", "te", "of", "ed", "is", "it", "al", "ar", "st", "to", "nt", "ng", "ou", "ha", "se", "ve", "me"}


def min_jerk(t):
    t = max(0.0, min(1.0, t))
    return 10 * t ** 3 - 15 * t ** 4 + 6 * t ** 5


def bezier(p0, p1, p2, p3, u):
    a = (1 - u) ** 3
    b = 3 * (1 - u) ** 2 * u
    c = 3 * (1 - u) * u ** 2
    d = u ** 3
    return (a * p0[0] + b * p1[0] + c * p2[0] + d * p3[0], a * p0[1] + b * p1[1] + c * p2[1] + d * p3[1])


def neighbours(ch):
    low = ch.lower()
    for r, row in enumerate(QWERTY):
        i = row.find(low)
        if i >= 0:
            out = [row[j] for j in (i - 1, i + 1) if 0 <= j < len(row)]
            return [o.upper() if ch.isupper() else o for o in out]
    return []


class Human:
    def __init__(self, pg, start=(470.0, 70.0), seed=7, hz=60, fitts=(60, 70), dwell=(50, 110), hold=(40, 70), after=(70, 160),
                 key_median=38, key_clamp=(18, 110), space_pause=(60, 120), comma_pause=(120, 220), typos=0, thinking=False):
        """Defaults are the quick hand Armand asked for (2026-12-16): Fitts a=60 ms, b=70 ms; dwell 50-110 ms; press held 40-70 ms; 70-160 ms after a
        click; typing median 38 ms a key (clamp 18-110) with short pauses only. `typos` (default 0 = OFF; Armand does not want typos in recordings)
        sets how many typos are made and fixed per type() call; `thinking` (default False) adds long pauses at commas."""
        self.fitts, self.dwell, self.hold, self.after = fitts, dwell, hold, after
        self.key_median, self.key_clamp, self.space_pause, self.comma_pause = key_median, key_clamp, space_pause, comma_pause
        self.typos, self.thinking = typos, thinking
        self.pg = pg
        self.r = random.Random(seed)
        self.hz = hz
        self.x, self.y = start
        self.log = []  # (time.time(), x, y) for every pointer position sent
        pg.mouse.move(self.x, self.y)
        self.log.append((time.time(), self.x, self.y))

    # ---- time -----------------------------------------------------------------------------------------------------------------------------
    def sleep(self, ms):
        if ms > 0:
            self.pg.wait_for_timeout(ms)

    def rest(self, lo=300, hi=800):
        self.sleep(self.r.uniform(lo, hi))

    # ---- pointer --------------------------------------------------------------------------------------------------------------------------
    def _aim(self, box):
        w, h = box["width"], box["height"]
        return box["x"] + w * self.r.uniform(0.25, 0.75), box["y"] + h * self.r.uniform(0.25, 0.75)

    def _duration(self, dist, width):
        a, b = self.fitts
        b *= self.r.uniform(0.9, 1.1)
        t = a + b * math.log2(dist / max(width, 8) + 1)
        return t * self.r.uniform(0.85, 1.15) / 1000

    def _travel(self, tx, ty, T, tremor=True):
        p0 = (self.x, self.y)
        p3 = (tx, ty)
        dx, dy = p3[0] - p0[0], p3[1] - p0[1]
        D = math.hypot(dx, dy)
        if D < 0.5:
            return
        nx, ny = -dy / D, dx / D
        side = self.r.choice((-1, 1))
        off = D * self.r.uniform(0.05, 0.15) * side
        p1 = (p0[0] + dx * 0.33 + nx * off, p0[1] + dy * 0.33 + ny * off)
        p2 = (p0[0] + dx * 0.67 + nx * off * self.r.uniform(0.8, 1.2), p0[1] + dy * 0.67 + ny * off * self.r.uniform(0.8, 1.2))
        amp = self.r.uniform(0.5, 1.5)
        f = [self.r.uniform(2.5, 6.5) for _ in range(4)]
        ph = [self.r.uniform(0, 6.28) for _ in range(4)]
        t0 = time.perf_counter()
        tick = 1.0 / self.hz
        k = 1
        while True:
            now = time.perf_counter() - t0
            if now >= T:
                break
            u = min_jerk(now / T)
            x, y = bezier(p0, p1, p2, p3, u)
            if tremor and T - now > 0.040:
                x += amp * (math.sin(6.28 * f[0] * now + ph[0]) + 0.5 * math.sin(6.28 * f[1] * now + ph[1])) / 1.5
                y += amp * (math.sin(6.28 * f[2] * now + ph[2]) + 0.5 * math.sin(6.28 * f[3] * now + ph[3])) / 1.5
            self.pg.mouse.move(x, y)
            self.log.append((time.time(), x, y))
            self.x, self.y = x, y
            nxt = k * tick - (time.perf_counter() - t0)
            k += 1
            if nxt > 0:
                self.pg.wait_for_timeout(nxt * 1000)
        self.pg.mouse.move(tx, ty)
        self.log.append((time.time(), tx, ty))
        self.x, self.y = tx, ty

    def move_to(self, box, width=None):
        """Move onto a bounding box ({x,y,width,height}): arc, minimum-jerk speed, Fitts time, sometimes an overshoot and a correction."""
        tx, ty = self._aim(box)
        D = math.hypot(tx - self.x, ty - self.y)
        T = self._duration(D, width or min(box["width"], box["height"]))
        if D > 300 and self.r.random() < 1 / 3:
            ux, uy = (tx - self.x) / D, (ty - self.y) / D
            over = self.r.uniform(6, 14)
            self._travel(tx + ux * over, ty + uy * over, T)
            self.sleep(self.r.uniform(40, 80))
            self._travel(tx, ty, self.r.uniform(0.12, 0.2), tremor=False)
        else:
            self._travel(tx, ty, T)

    def hover(self, loc):
        loc.scroll_into_view_if_needed()
        self.move_to(loc.bounding_box())

    def click(self, loc):
        box = loc.bounding_box()
        self.move_to(box)
        self.sleep(self.r.uniform(*self.dwell))
        self.pg.mouse.down()
        self.sleep(self.r.uniform(*self.hold))
        self.pg.mouse.up()
        self.sleep(self.r.uniform(*self.after))

    def rest_off(self, loc, below=34):
        """Slide the pointer to blank space just below a field, as people do before typing."""
        b = loc.bounding_box()
        self.move_to({"x": b["x"] + b["width"] * 0.55, "y": b["y"] + b["height"] + below, "width": 80, "height": 8}, width=60)
        self.sleep(self.r.uniform(60, 120))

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
        return len(text), time.perf_counter() - t0

    def paste(self, text):
        """Cmd+V style: a short pause, then the whole value at once."""
        self.sleep(self.r.uniform(80, 160))
        self.pg.keyboard.insert_text(text)
        self.sleep(self.r.uniform(60, 120))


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

    def encode(self, out, fps=30, crf=24, hold_end=0.6):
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
