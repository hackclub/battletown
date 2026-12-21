# Dashboard and game media

Fake data, local development copy, headless. Never production.

1. `export DATABASE_URL=postgres:///battletown_docs_media_dash DEV_SLACK_DIR=/nonexistent ADMIN_HCA_UIDS=dev-user` and load `~/.local/share/battletown-preview/dev-encryption.env`.
2. `bin/rails db:create db:schema:load db:seed`, then flags ON: dashboard_v2 earning_boosts quests team ship_screenshots shop_options; OFF: plinko merch_track email returning dashboard_tour eligibility_gate nps_prompt.
3. `bin/rails runner script/docs_media/dashboard_seed.rb` (idempotent; refuses outside development and on battletown_development).
4. Start a server on a free port (default 3197): `~/.local/share/battletown-preview/serve.sh $PWD 3197`.
5. First run only: sign in once and hold "Claim" on the free-sticker pop-up so it does not cover shots.
6. `uvx -q --from 'playwright==1.65.3' --with 'playwright==1.65.3' --with pillow python -I script/docs_media/dashboard_capture.py [slug ...]`
   Needs ffmpeg at /opt/homebrew/bin/ffmpeg. Browser is mapped so the app is at http://battletown.test (no localhost in invite links).
Notes: boss-hit lowers the boss's health each run (re-seed the DB to reset). State changes use psql and the commit pop-up's "Check again" request.
