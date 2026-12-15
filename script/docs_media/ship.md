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
   Stills: device scale 2, WebP; recording: ffmpeg H.264, played at 2x; the manifest is config/docs_media/ship.yml.

## After a capture run

Two stills are trimmed by hand after the script writes them, and `config/docs_media/ship.yml` holds the trimmed sizes and alt text. Run these once after `ship_capture.py`, then set the two sizes and alts in the manifest again (the script rewrites them):

    magick app/assets/images/docs/coins-locked.webp -crop 1280x1057+0+992 +repage -quality 90 app/assets/images/docs/coins-locked.webp
    magick app/assets/images/docs/onboarding-pledge.webp -crop 1280x1100+0+400 +repage -quality 90 app/assets/images/docs/onboarding-pledge.webp

coins-locked keeps only the coin table, the locked label and the switched-off button (the top half is the same as armoury-item). onboarding-pledge keeps the plan and the sign-up button.
