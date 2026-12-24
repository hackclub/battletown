# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :code, :state, :id_token, :access_token, :client_secret, :phone, :birthdate, :address,
  :street, :locality, :region, :postal, :zip,
  :project_idea, :idea, :repo_url, :repo_input, /\Arepo\z/, :demo_url, :hackatime_project, "project.name", :display_name, :slack_id, :time_zone, :coding_time, :coding_day_names, :prize_key, :referral_source,
  # The choices a player's goal holds (users.prize_options, { group key => option key }), like `prize_key`: in the SQL bind values.
  :prize_options,
  # The public profile name (a chosen name) and the profile's opaque address segment.
  :profile_name, :slug,
  # Exactly `name`: project names are free text, and this also hides the database logger's bind values at debug level.
  /\Aname\z/,
  # The staff search boxes (users: a display name, Slack id, Hack Club Auth id or email; projects: a name or repo fragment) go in
  # `q`; the Hack Club Auth id column appears as a bound SQL value too; `details` is the flag details free text.
  /\Aq\z/, :hca_uid, :details,
  # The staff Crescent page: the Battletown account (an email or an id) typed into the attach form.
  /\Aaccount\z/,
  # The staff ship event page: the Battletown account (an email or an id) typed into the give-by-hand form.
  /\Aperson\z/,
  # A parcel's tracking number (tracking[number], tracking_number ...) is semi-sensitive: never in the log.
  :tracking,
  # The team link pasted on the onboarding team step: it carries the team's invite token.
  :crew_link,
  :note, :approval_message, :technical_features, :overrides, :idempotency_key, :description, :reason, :comment,
  # The NPS survey's two optional answers (free text from a teen, in params and in the SQL bind values) and the signed window of Orpheus's form.
  /\Adoing_well\z/, /\Aimprove\z/, /\Awindow\z/,
  # The Airtable push's token (AIRTABLE_TOKEN) and any param or key that names it: never in a log line.
  :airtable,
  # Staff-written text stored with an audit event (`metadata`, a JSON object with the reason) and in a private staff note (`body`): keep both out of the SQL log's bind values.
  :metadata, /\Abody\z/,
  # The Block Kit pasted into an engine DM's variant (message[variants][n][blocks_json], stored in `blocks`): staff-written wording, like `body`, in params and in the SQL bind values.
  /\Ablocks_json\z/, /\Ablocks\z/,
  # Screenshot uploads: an uploaded file's log line would carry its original file name (often a real name); the alt text is free text.
  :images,
  # The boss library (/admin/bosses/images, /names): the files of an upload (their original names travel in the multipart params), a
  # picture's description (`alt`, staff-written free text), the stored bytes (SQL bind values) and the name list's text box. These keys
  # are matched exactly: the substring filters above only know the old `art_*` names, and `alt` or `content` as substrings would hide too much.
  :art_upload, :art_alt, :art_content,
  # A staff-written daily quest's title (the description is filtered above).
  /\Atitle\z/,
  /\Afiles\z/, /\Aalt\z/, /\Acontent\z/, /\Anames\z/, /\Aadd\z/,
  # Shipping addresses (projects/battletown/specs/contract.md): the fields of an address, the encrypted offer's payload, the checkout's draft key and the
  # Hack Club Auth address id travel in params, SQL binds and sessions only, never in a log line.
  # The dashboard's to-do list (a project's `todos`): short free text the person wrote, in params and in the SQL bind values.
  :todos,
  # The tutorial guard: what a teen says they changed to make a project their own (free text, like the ship description) and the tutorial's link, in params and SQL binds.
  :made_it_own, :quest_notes, :tutorial_url, :based_on_tutorial, :tutorial_based,
  /\Aline_[12]\z/, :city, :recipient, :payload, :draft, :address_id, :hca_address, :purge_after,
  # What a player ordered, like `prize_key`: the colour and size they picked (`options[colour]`, in the form body and in the item page's query string),
  # and the order's own copy of the words (`option_label`, `group_label`, SQL bind values). Staff-side, the option editor's forms carry the labels
  # (`shop_option`, `shop_option_group`). Exact names: `options` as a substring would also hide unrelated settings. A request line is filtered
  # before it is parsed, so its keys read `options%5Bcolour%5D` (or `options[colour]`): the first pattern covers those spellings too.
  /\Aoptions(\z|\[|%5B)/i, /\A(option|group)_label\z/, /\Ashop_option(_group)?\z/,
  # The onboarding quiz's answers about the person. `heard_about` is the "How did you find us?" step: the chip's label or, for "Other", the
  # words they typed (`heard_about_other`, up to 500 characters); as a substring it covers both and the column. The generic quiz steps send
  # `answer[value]` / `answer[values][]` (what is stopping them, how much they have coded: exactly `answer`, which hides the whole hash);
  # `coding_experience`, `project_kind`, `guide_choice` and `pace_minutes` are the same answers once saved, and `age_group` is the age gate.
  :heard_about, :motivation, /\Aanswers?\z/, :coding_experience, :project_kind, :guide_choice, :pace_minutes, :age_group, :nickname,
  # The player's daily goal (their pace, as it stood) on each settled day: daily_results.personal_goal_minutes / personal_goal_streak, written by
  # Game::Settle as SQL binds, which this name hides in a debug SQL log. A substring: it covers both columns.
  :personal_goal,
  # The Hackatime project picker lists the person's own Hackatime project names in hidden fields (`hackatime_link[shown][]`): exactly `shown`.
  /\Ashown\z/,
  # The in-app survey (POST /nps, `nps[score]`, `nps[doing_well]`, `nps[improve]`): an answer given as a named person, so the whole `nps` hash is
  # hidden (the free-text names are covered above; this also takes the score).
  /\Anps\z/,
  # A Slack profile picture's stored bytes (SQL bind values), an upload's own field (a shop item's `image`, a screenshot's `file`: the log would
  # carry its original file name) and the error text a sign-in provider may send back to the callback.
  /\Apicture\z/, /\A(image|file)\z/, :error_description,
  # Cloudflare R2 (ImageStore): an object's key (an opaque path under images/, in SQL bind values) and the two credentials. `_key` and `secret` above
  # already match these as substrings; they are named so that renaming one of the matches cannot quietly stop covering them.
  :storage_key, :object_key, :access_key_id, :secret_access_key
]
