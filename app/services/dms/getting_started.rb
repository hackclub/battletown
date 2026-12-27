module Dms
  # The getting-started DM: one message to a player who signed up, connected Hackatime and has never had any coding time, which becomes a small branching
  # conversation. Each button press edits the same message in place to the next step (Dms::ButtonHandler hands the press to .press); "Check if it works" looks
  # at the player's real Hackatime time and answers works or not_yet. The approved script, word for word, is the data below.
  #
  # Where each part is edited:
  #   the opening message (key "start")   /admin/messages, like every other DM: its text, its three buttons' labels. The buttons' ids (go_1 .. go_3) and
  #                                        values (ht, idea, other) decide where they lead and are kept in code (START_CHOICES): change a label, not those.
  #   every later step                    STEPS below: the text and the buttons of each step, in one place. A step's button either leads to another step
  #                                        (`to`) or opens a page (`link`, one of LINKS). Deploy to change one.
  #
  # Audience: the same rule as Dms::PluginSetup (onboarded, a Hackatime connection 24 hours old that has synced and is healthy, no Hackatime hour entry ever;
  # PluginSetup.connected_without_time?), same timing (comfort lane, waits for the player to stop coding). It is sent once per person ever (max_sends_per_user 1).
  # PluginSetup stays in place, off. The two never go to the same person: PluginSetup steps aside while this message is on or was ever sent to the player, and this
  # message steps aside for anyone PluginSetup already reached.
  #
  # The path of a conversation is kept in the send's `vars` (no new table): gs_step the step on screen, gs_path every press in order ({"s": step, "at": epoch}),
  # gs_first the first choice, gs_checking the moment a check started (so a double press does not check twice). Count why people do not start with
  # Dms::GettingStarted.first_choice_counts (the query is in its comment).
  module GettingStarted
    KEY = "getting_started".freeze
    START = "start".freeze
    CHECK = "check".freeze
    WORKS = "works".freeze
    NOT_YET = "not_yet".freeze
    ACTION = "go".freeze # every step button is "dm:getting_started:go_<n>"; the target step is in the button's value (Dms::ButtonHandler strips the _<n>)
    START_CHOICES = { "ht" => "Hackatime", "idea" => "what to work on", "other" => "something else" }.freeze
    LINK_BASE = 100 # tracked link positions start here, so they never meet the opening message's own buttons (Content.link_target)
    CHECK_TTL = 30 # seconds a check is "in flight": a second press inside it is ignored
    MAX_PATH = 100

    HELP_CHANNEL_ID = (ENV["SLACK_HELP_CHANNEL_ID"].presence || "C0CUFJFTQ9E").freeze # #battletown-help in the Hack Club Slack

    Step = Data.define(:text, :buttons)
    Button = Data.define(:label, :to, :link, :primary)

    # Where a link button goes, by name. The position of a name in this list is its tracked address (/m/:token?b=<LINK_BASE + position>): add new ones at the end.
    LINKS = {
      vscode_guide: -> { editor_url("vscode") },
      cursor_guide: -> { editor_url("cursor") },
      jetbrains_guide: -> { editor_url("jetbrains") },
      editor_guides: -> { OnboardingsHelper::HACKATIME_EDITOR_GUIDES_URL },
      help: -> { "https://hackclub.enterprise.slack.com/archives/#{HELP_CHANNEL_ID}" },
      dashboard: -> { Notifications::Links.dashboard },
      jams: -> { Jams::URL }
    }.freeze

    def self.editor_url(key) = OnboardingsHelper::HACKATIME_EDITORS.find { |editor| editor[:key] == key }.fetch(:url)
    def self.go(label, to, primary: false) = Button.new(label: label, to: to, link: nil, primary: primary)
    def self.open(label, link, primary: false) = Button.new(label: label, to: nil, link: link, primary: primary)
    def self.editor_steps(editor, link, steps)
      Step.new(text: "okay so for #{editor}:\n\n#{steps}\n\nthen hit the button and i'll check if it's working",
               buttons: [ go("Check if it works", CHECK, primary: true), open("Open the full guide", link), go("Back", "ht") ])
    end
    def self.idea_step(text, *buttons) = Step.new(text: text, buttons: buttons)
    private_class_method :go, :open, :editor_steps, :idea_step

    HELP = "<##{HELP_CHANNEL_ID}>".freeze # Slack shows it as #battletown-help, a link to the channel

    STEPS = {
      "ht" => Step.new(text: "no problem! what do you code in?",
                       buttons: [ go("VS Code", "vs"), go("Cursor", "cursor"), go("JetBrains", "jetbrains"), go("Something else", "editor"), go("Back", START) ]),
      "vs" => editor_steps("VS Code", :vscode_guide,
                           "1. open Extensions, search for Hackatime Time Tracker and install it (not the one just called Hackatime, that one's unofficial)\n2. restart VS Code and code for a couple of minutes"),
      "cursor" => editor_steps("Cursor", :cursor_guide, "1. open Extensions, search for WakaTime and install it\n2. reload Cursor if it asks, then code for a couple of minutes"),
      "jetbrains" => editor_steps("JetBrains", :jetbrains_guide,
                                  "1. go to Settings, Plugins, Marketplace, then search for WakaTime and install it\n2. accept the notice, restart the IDE and code for a couple of minutes"),
      "editor" => Step.new(text: "there's a guide for pretty much every editor here, find yours and follow the steps\n\nthen code for a couple of minutes, hit the button and i'll check if it's working",
                           buttons: [ go("Check if it works", CHECK, primary: true), open("Find my editor", :editor_guides), go("Back", "ht") ]),
      WORKS => Step.new(text: "it's working!! i can see your coding time :)\n\nlast thing, pick your project on battletown so your time starts counting",
                        buttons: [ open("Pick my project", :dashboard, primary: true) ]),
      NOT_YET => Step.new(text: "i can't see any time yet, it can take a few minutes to show up\n\nif it's still not working, ask in #{HELP} and someone will help you out",
                          buttons: [ go("Check again", CHECK, primary: true), open("Ask in #battletown-help", :help), go("Back", "ht") ]),
      "idea" => Step.new(text: "that's okay! what sounds fun?",
                         buttons: [ go("A game", "game"), go("A website", "web"), go("A Slack bot", "bot"), go("Show me a guide", "guide"), go("Back", START) ]),
      "game" => idea_step("what about a small platformer with one really good mechanic?\n\nit doesn't have to be big, you can ship a small version first and keep adding to it",
                          go("I'm gonna make it", "go", primary: true), go("Another idea", "game2"), go("Back", "idea")),
      "game2" => idea_step("what about a multiplayer game you can play with your friends?", go("I'm gonna make it", "go", primary: true), go("Another idea", "game"), go("Back", "idea")),
      "web" => idea_step("what about a personal site that shows off everything you've made?", go("I'm gonna make it", "go", primary: true), go("Another idea", "web2"), go("Back", "idea")),
      "web2" => idea_step("what about a tool that does a chore you hate doing every day?", go("I'm gonna make it", "go", primary: true), go("Another idea", "web"), go("Back", "idea")),
      "bot" => idea_step("what about a Slack bot that makes your friends' lives easier?", go("I'm gonna make it", "go", primary: true), go("Back", "idea")),
      "guide" => idea_step("jams are a good place to start! pick one, follow along, then make it your own :)", open("Browse jams", :jams, primary: true), go("Back", "idea")),
      "go" => Step.new(text: "yay!! i'm excited to see it :)\n\nis your Hackatime set up? your time only counts if it's tracking",
                       buttons: [ go("Yep, all good", "end", primary: true), go("I need help setting it up", "ht") ]),
      "end" => Step.new(text: "awesome, start coding and then pick your project on battletown so your time counts", buttons: [ open("Open Battletown", :dashboard, primary: true) ]),
      "other" => Step.new(text: "okay! ask in #{HELP} and tell us what's going on, someone will help you out :)",
                          buttons: [ open("Ask in #battletown-help", :help, primary: true), go("Back", START) ])
    }.freeze

    module_function

    # --- who it goes to ---

    # A Dms::Pacing::Candidate (or nil): the same audience, lane and timing as PluginSetup, once per person ever.
    def candidate(state)
      user = state.user
      return nil unless user&.onboarded?
      return nil if Engine.check(user: user, key: KEY, subject_key: KEY, now: state.now).last
      return nil if reached_by_plugin_setup?(user)
      return nil unless PluginSetup.connected_without_time?(user, state.now)

      Pacing::Candidate.build(key: KEY, lane: "comfort", need: :plugin, subject_key: KEY, idle_only: true)
    end

    # PluginSetup steps aside for anyone this message is on for or has been sent to.
    def takes_over?(user)
      DmMessage.where(key: KEY, enabled: true).exists? || DmSend.where(user_id: user.id, dm_message_id: DmMessage.where(key: KEY).select(:id), test: false).exists?
    end

    def reached_by_plugin_setup?(user) = DmSend.counted.where(user_id: user.id, dm_message_id: DmMessage.where(key: PluginSetup::KEY).select(:id)).exists?

    # --- what is on screen ---

    # The step a conversation has moved on to (nil at the opening message, which Dms::Content builds from the message's own variant).
    def step_for(send)
      return nil unless send.dm_message.key == KEY

      step = send.vars["gs_step"].to_s
      step if step != START && STEPS.key?(step)
    end

    # The text and buttons of `step_id` for this send, as Dms::Content (so a link button is a tracked address and an action button carries the send's token).
    def content(send, step_id)
      step = STEPS.fetch(step_id)
      section = { type: "section", text: { type: "mrkdwn", text: step.text } }
      elements = step.buttons.each_with_index.map { |button, index| element(send, button, index) }
      Content.new(text: step.text, blocks: [ section, { type: "actions", elements: elements } ], still: [ section ])
    end

    def element(send, button, index)
      style = button.primary ? "primary" : nil
      if button.link
        position = LINK_BASE + LINKS.keys.index(button.link)
        Content.link_button(button.label, Notifications::Links.dm_click(send.token, position), action_id: "dm:#{KEY}:link_#{position}", style: style)
      else
        Content.action_button(button.label, action_id: "dm:#{KEY}:#{ACTION}_#{index + 1}", value: { t: send.token, v: button.to }, style: style)
      end
    end
    private_class_method :element

    # The address behind a tracked link position, or nil when the position is not one of ours.
    def link_target(position)
      name = LINKS.keys[position.to_i - LINK_BASE] if position.is_a?(Integer) && position >= LINK_BASE
      name && Content.web_address(LINKS.fetch(name).call)
    end

    # The steps a press may lead to from `step_id`.
    def targets_from(step_id) = step_id == START ? START_CHOICES.keys : STEPS.fetch(step_id).buttons.filter_map(&:to)

    # Every step, for the tests: each step is a key of STEPS (or the check), and each is reachable from the opening message.
    def reachable = walk([ START ], Set.new)

    def walk(queue, seen)
      queue.each do |step|
        next unless seen.add?(step)

        walk(step == CHECK ? [ WORKS, NOT_YET ] : targets_from(step), seen)
      end
      seen
    end
    private_class_method :walk

    # --- a press ---

    # What a player's press on a step button does (Dms::ButtonHandler calls it for this message's buttons, after it checked who pressed). Goes to `target` when
    # the step on screen has a button leading there; a button that does not belong to the step on screen (a double press, a late tap on an old screen) shows the
    # step on screen again and changes nothing. Returns false when `target` is no step at all (the handler then says the button is not active). The database row
    # is locked only for the bookkeeping, never across Hackatime or Slack.
    def press(send, action, target)
      target = target.to_s
      return false unless STEPS.key?(target) || [ START, CHECK ].include?(target)

      shown, checking = advance(send, target)
      shown = finish_check(send) if checking
      show(send, action, shown) if shown
      true
    end

    # [step to show, whether a check must run]. [nil, false] when there is nothing to show (the card was closed, or a check is already running).
    def advance(send, target)
      send.with_lock do
        next [ nil, false ] if send.retired_at

        vars = send.vars.deep_dup
        current = STEPS.key?(vars["gs_step"].to_s) ? vars["gs_step"] : START
        now = Time.current
        send.acted_at ||= now
        send.action = ACTION
        if targets_from(current).exclude?(target)
          send.save!
          next [ current, false ]
        end
        if target == CHECK
          next [ nil, false ] if vars["gs_checking"].to_i > now.to_i - CHECK_TTL

          vars["gs_checking"] = now.to_i
          record(vars, CHECK, now)
          send.update!(vars: vars)
          next [ nil, true ]
        end
        record(vars, target, now)
        vars["gs_step"] = target
        send.update!(vars: vars)
        [ target, false ]
      end
    end
    private_class_method :advance

    # The check: Hackatime time already stored answers it; with none, the player's own sync runs first (the same one the dashboard asks for, with its throttle).
    # Nothing that goes wrong counts as working.
    def check(user)
      PluginSetup.hackatime_time?(user) || Hackatime::SyncNow.now(user)
      PluginSetup.hackatime_time?(user) ? WORKS : NOT_YET
    rescue StandardError => error
      Rails.logger.warn("dms.getting_started check_failed #{error.class}")
      NOT_YET
    end

    def finish_check(send)
      result = check(send.user)
      send.with_lock do
        vars = send.vars.deep_dup
        vars.delete("gs_checking")
        if send.retired_at # a later message took the card over while we looked: leave it as it is
          send.update!(vars: vars)
          next nil
        end
        record(vars, result, Time.current)
        vars["gs_step"] = result
        send.update!(vars: vars)
        result
      end
    end
    private_class_method :finish_check

    def record(vars, step, now)
      vars["gs_path"] = (Array(vars["gs_path"]) + [ { "s" => step, "at" => now.to_i } ]).last(MAX_PATH)
      vars["gs_first"] ||= step if START_CHOICES.key?(step)
    end
    private_class_method :record

    def show(send, action, step)
      content = Content.for_send(send.reload) if step == START || STEPS.key?(step)
      return ButtonHandler.update(action, text: ButtonHandler::NOT_ACTIVE) unless content

      result = Notifications::Slack.adapter.update_message(channel: action.channel, ts: action.message_ts, text: content.text, blocks: content.blocks)
      Rails.logger.warn("dms.getting_started update_failed code=#{result.error_code}") unless result.ok?
    end
    private_class_method :show

    # Whether the player pressed anything yet.
    def opened?(send) = send.acted_at.present? || send.vars["gs_path"].present?

    # How many people chose each first answer, test sends left out (the answer to "why don't people start"). The same in SQL:
    #   SELECT s.vars ->> 'gs_first' AS first_choice, COUNT(*) FROM dm_sends s JOIN dm_messages m ON m.id = s.dm_message_id
    #   WHERE m.key = 'getting_started' AND NOT s.test AND s.status = 'sent' GROUP BY 1 ORDER BY 2 DESC;   (null = never pressed anything)
    def first_choice_counts
      DmSend.counted.where(status: "sent", dm_message_id: DmMessage.where(key: KEY).select(:id)).group(Arel.sql("vars ->> 'gs_first'")).count
    end
  end
end
