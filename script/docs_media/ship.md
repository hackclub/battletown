# Ship, review, set-up and Armoury media

Everything is captured headless from a local development copy with fake people (never production).

1. Create a throwaway database and a server: `DATABASE_URL=postgres:///battletown_docs_media_ship`, port 3192, started with
   `~/.local/share/battletown-preview/serve.sh <worktree> 3192` (needs `bin/rails tailwindcss:build` once).
2. Draw the fake screenshots: `python script/docs_media/ship_make_screens.py tmp/docs_media/shots` (Playwright).
3. Seed: `bin/rails runner script/docs_media/ship_seed.rb` (refuses anything but a development database that is not battletown_development).
4. Put a few prizes on sale for the Armoury shots: a small price list in tmp/docs_media/sale.yml, then
   `bin/rails shop:sale:apply FILE=tmp/docs_media/sale.yml APPLY=1`.
5. Capture: `python script/docs_media/ship_capture.py [group ...]` with groups ship-pages, fill, checks, quests, onboarding, pages
   (no group = all). `--relogin` signs the fake people in again (script/docs_media/ship_persona.rb restores their names).
   Stills: device scale 2, WebP; the manifest is config/docs_media/ship.yml. The `armoury` still is no longer captured (armoury-sale shows the shelf).
   The `fill` recording (ship-form-fill) is recorded quickly for real, never time-stretched: it uses `script/docs_media/human.py` (the real macOS
   cursors, exported by `swift script/docs_media/export_cursors.swift` into script/docs_media/cursors/; pointer model: the sigma-lognormal, two-submovement
   model of aimed hand movement, i.e. Fitts's-law time 130 + 105 x log2(D/W+1) ms (floored at about 1.7 ms per px so a 60 fps frame step stays under
   40 px), a primary stroke that covers about 94 percent of the distance with a tiny aim error and a 1 to 2.5 percent bow, plus an overlapping corrective
   stroke that lands it, each stroke a lognormal cumulative curve; no Bezier arcs, no tremor; samples sent at 120 Hz; a click is press, a 0.5 to 1.5 px
   slip, release; the cursor hides on the first keystroke or paste and reappears on the next move; about 38 ms a key with no typos, since Armand does not
   want them; a pasted URL) and its own DevTools screencast for the page. The real cursor is composited onto every output frame at 60 fps from the
   120 Hz pointer log (`Recorder.encode_with_cursor`), because the screencast alone only delivers a frame when the page changes. Encoded at 60 fps with
   ffmpeg, yuv420p. The clip is about 8 s and ends on the README box ticked, held 0.8 s. Use `human.py` for every
   later recording.
   `UPLOAD_SHOT` at the top of the fill section of ship_capture.py is the project picture uploaded in the recording; it is `None` for now, so the
   recording stops before the screenshot step. `SEED=n` changes the pointer and typing variation.

## After a capture run (the two hand trims below still apply; the recording needs none)

Two stills are trimmed by hand after the script writes them, and `config/docs_media/ship.yml` holds the trimmed sizes and alt text. Run these once after `ship_capture.py`, then set the two sizes and alts in the manifest again (the script rewrites them):

    magick app/assets/images/docs/coins-locked.webp -crop 1280x1057+0+992 +repage -quality 90 app/assets/images/docs/coins-locked.webp
    magick app/assets/images/docs/onboarding-pledge.webp -crop 1280x1100+0+400 +repage -quality 90 app/assets/images/docs/onboarding-pledge.webp

coins-locked keeps only the coin table, the locked label and the switched-off button (the top half is the same as armoury-item). onboarding-pledge keeps the plan and the sign-up button.
