module Quests
  # The first week of daily quests, written ahead of time: three a day (one easy, one medium, one hard) for seven days, 21 in all. They are the
  # same hand-written rows staff would add on the admin schedule page (Quest, one per day per difficulty), scheduled from `start` on.
  #
  # Safe to run twice: a quest whose title already exists among the daily (non-legacy) quests is skipped, whatever day it was given. It never
  # touches the `quests` Flipper flag, so nothing shows until staff turn that on.
  module FirstWeek
    QUESTS = [
      [ 0, "easy", "Add a dark mode", "A toggle that switches your project to dark colors" ],
      [ 0, "medium", "README with a GIF", "README with a GIF or screenshot of it running" ],
      [ 0, "hard", "Deploy it live", "Anyone can open your project from a public link" ],
      [ 1, "easy", "Add a sound effect", "One sound plays on a click, hit or win" ],
      [ 1, "medium", "Add a high score", "Best score or time is saved and shown again" ],
      [ 1, "hard", "Add keyboard controls", "Play or use it fully without a mouse" ],
      [ 2, "easy", "Add a favicon", "Your own icon shows in the browser tab" ],
      [ 2, "medium", "Make it phone friendly", "Looks and works right on a phone-sized screen" ],
      [ 2, "hard", "Write 5 tests", "Five passing tests, shown in the repo or a log" ],
      [ 3, "easy", "Add an About page", "A page saying what it is and who made it" ],
      [ 3, "medium", "Add a loading state", "Show a spinner or message while something loads" ],
      [ 3, "hard", "Add a save feature", "Progress is kept after you reload or restart" ],
      [ 4, "easy", "Add a duck somewhere", "Put a duck in your project. Quack counts too" ],
      [ 4, "medium", "Handle bad input", "Odd or empty input gets a friendly message" ],
      [ 4, "hard", "Add a settings screen", "Let people change at least three options" ],
      [ 5, "easy", "Add a color theme", "Pick a palette and use it everywhere" ],
      [ 5, "medium", "Add a cheat code", "A hidden input or key combo does something fun" ],
      [ 5, "hard", "Add a leaderboard", "Show a top-5 list of scores, even if local" ],
      [ 6, "easy", "Add a devlog entry", "Write what you built and learned, with a picture" ],
      [ 6, "medium", "Add an animation", "Something moves smoothly: a fade, bounce or slide" ],
      [ 6, "hard", "Record a demo video", "A short clip of the project, linked in your README" ]
    ].freeze

    module_function

    # Adds the quests that are missing, day 1 on `start`. Returns how many it created.
    def call(start: Quest.latest_zone_today + 1)
      created = 0
      QUESTS.each do |offset, difficulty, title, description|
        next if Quest.daily.exists?(title: title)

        # Saved without validation: a rerun on a later day must still work, and the text and difficulty are checked by the test.
        Quest.new(starts_on: start + offset, title: title, description: description, difficulty: difficulty).save!(validate: false)
        created += 1
      end
      created
    end
  end
end
