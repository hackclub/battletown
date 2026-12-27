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
   ffmpeg, yuv420p. The project in the recording is Armand's real game "space game" (seed project "space game", Hackatime project "space-game", repo https://github.com/NanoMars/space-game); the typed line describes what is visible in the screenshot, and `UPLOAD_SHOT` is a real screenshot of the game (`script/docs_media/spacegame/gameplay-2.png`, taken by running the itch.io HTML5 build headless in Chromium with software GL; `screenshot-1.png` is only the page's title card). The screenshot step blurs the description box and waits for its save before the click, because a save that finishes after the picture is chosen resets the tile (a form quirk); the capture asserts the tile is still saved at the end. The clip is about 11 s and ends on the README box ticked, held 0.8 s. Use `human.py` for every
   later recording.
   `SEED=n` changes the pointer and typing variation.

## After a capture run (the two hand trims below still apply; the recording needs none)

Two stills are trimmed by hand after the script writes them, and `config/docs_media/ship.yml` holds the trimmed sizes and alt text. Run these once after `ship_capture.py`, then set the two sizes and alts in the manifest again (the script rewrites them):

    magick app/assets/images/docs/coins-locked.webp -crop 1280x1057+0+992 +repage -quality 90 app/assets/images/docs/coins-locked.webp
    magick app/assets/images/docs/onboarding-pledge.webp -crop 1280x1100+0+400 +repage -quality 90 app/assets/images/docs/onboarding-pledge.webp

coins-locked keeps only the coin table, the locked label and the switched-off button (the top half is the same as armoury-item). onboarding-pledge keeps the plan and the sign-up button.

## Dead pauses are cut after capture

The form saves in the background after the description and after the screenshot, and the capture waits for each save, which leaves two stretches where nothing moves. They are cut from the finished file (frame numbers are 0-based and belong to the 673-frame capture; re-check them after a new capture):

    ffmpeg -i capture.mp4 -vf "select='not(between(n,224,247)+between(n,257,297)+between(n,394,474))',setpts=N/60/TB" -r 60 -c:v libx264 -preset slow -crf 20 -pix_fmt yuv420p -movflags +faststart -an ship-form-fill.mp4
