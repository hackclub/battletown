require "test_helper"
require_relative "../support/bosses_helper"
require_relative "../support/admin_sign_in"

# The list of silly boss names (/admin/bosses/names): one text box to edit the whole list, and a small box to add a single name.
class AdminBossNamesTest < ActionDispatch::IntegrationTest
  include BossesHelper
  include AdminSignIn

  PATH = "/admin/bosses/names".freeze

  def names = BossName.alphabetical.pluck(:name)

  def audit_rows = AdminAuditEvent.where(action: "boss_names_updated").order(:id).to_a

  def seed_names(*list) = list.each { |name| BossName.create!(name: name) }

  def version = css_select("input[name='boss_names[version]']").first["value"]

  # Saves `text` from the page as it was drawn (so the version matches).
  def save(text)
    get PATH
    patch PATH, params: { boss_names: { names: text, version: version } }
  end

  test "signed-out visitors and non-admins get the plain 404 on every verb, and nothing is written" do
    seed_names("Gary the Garbage Collector")
    requests = lambda do
      get PATH
      assert_response :not_found
      patch PATH, params: { boss_names: { names: "Hacked", version: "x" } }
      assert_response :not_found
      put PATH, params: { boss_names: { add: "Hacked" } }
      assert_response :not_found
      delete PATH, params: { boss_names: { confirm: "remove" } }
      assert_response :not_found
    end
    requests.call
    sign_in_as users(:onboarded)
    requests.call
    assert_equal [ "Gary the Garbage Collector" ], names
    assert_empty audit_rows
  end

  test "the page shows the whole list in one text box, one name a line, with a count" do
    seed_names("The Null Pointer", "Sir Segfault the Unhandled", "gary the GC")
    as_admin
    get PATH
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "title", text: "Admin boss names - Battletown"
    assert_select "textarea[name='boss_names[names]']", text: "gary the GC\nSir Segfault the Unhandled\nThe Null Pointer" # alphabetical, ignoring case
    assert_select "h2", text: /The whole list \(3 names\)/
    assert_select "form input[name='boss_names[add]'][required]", 1
    assert_select "nav.admin-boss-tabs a[aria-current=page]", text: "Names (3)"
    assert_select "#boss-names-hint", text: /paste them on new lines/
  end

  test "the notices say '1 name', never '1 names'" do
    as_admin
    save("Solo")
    assert_equal "Added 1, removed 0, 1 name now.", flash[:notice]
    save("Solo")
    assert_equal "No change: 1 name in the list.", flash[:notice]
    save("Other")
    assert_equal "Added 1, removed 1, 1 name now.", flash[:notice]
    BossName.delete_all
    patch PATH, params: { boss_names: { add: "Only one" } }
    assert_equal "Added to the list: 1 name now.", flash[:notice]
    delete PATH, params: { boss_names: { confirm: "remove" } }
    assert_equal "Removed the only name. New bosses are called \"Boss N\" until you add some.", flash[:notice]
  end

  test "pasting many names adds them all, tidies them and drops blanks and repeats" do
    as_admin
    save("  Gary   the Garbage Collector \n\n\nsir segfault\r\n   \nSIR SEGFAULT\nThe Null Pointer\r\n")
    assert_redirected_to PATH
    assert_equal "Added 3, removed 0, 3 names now.", flash[:notice]
    assert_equal [ "Gary the Garbage Collector", "sir segfault", "The Null Pointer" ], names, "the first spelling of a repeat is kept"
  end

  test "removing a line removes the name, and a name that stays keeps its row" do
    seed_names("Keep me", "Remove me", "Also remove")
    kept = BossName.find_by!(name: "Keep me")
    as_admin
    save("Keep me\nA brand new one")
    assert_equal "Added 1, removed 2, 2 names now.", flash[:notice]
    assert_equal [ "A brand new one", "Keep me" ], names
    assert_equal kept.id, BossName.find_by!(name: "Keep me").id
  end

  test "a name that only changes its capital letters is re-spelled, and that alone writes nothing to the trail" do
    seed_names("gary the gc", "Other")
    as_admin
    save("Gary The GC\nOther")
    assert_equal "No change: 2 names in the list.", flash[:notice]
    assert_equal [ "Gary The GC", "Other" ], names
    assert_empty audit_rows, "a re-spelling alone is not a change worth a trail row"
  end

  test "saving an empty or blank box never removes a name: it is refused with a message that points to Remove all names" do
    seed_names(*(1..33).map { |number| "Name #{number}" })
    as_admin
    [ "", "   ", "\n\n  \r\n \t" ].each do |blank|
      save(blank)
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /The box is empty, so nothing was removed.*Remove all names/
      assert_select "h2", text: /The whole list \(33 names\)/
      assert_equal 33, BossName.count
    end
    assert_empty audit_rows
    assert_empty AdminAuditEvent.where(action: "boss_names_cleared")
  end

  test "an empty box on an already empty list is just a no-op" do
    as_admin
    save("")
    assert_redirected_to PATH
    assert_equal "No change: 0 names in the list.", flash[:notice]
  end

  test "Remove all names needs the confirmation and then empties the list with its own audit row" do
    seed_names("Gary the Garbage Collector", "The Null Pointer", "Sir Segfault")
    as_admin
    get PATH
    assert_select "section[aria-labelledby=remove-names-title] form[method=post][data-turbo-confirm=?]", "Remove all 3 names for good?" do
      assert_select "input[name=_method][value=delete]"
      assert_select "input[type=checkbox][name='boss_names[confirm]'][value=remove][required]"
      assert_select "input[type=submit][value='Remove all names']"
    end

    [ {}, { confirm: "" }, { confirm: "yes" }, { confirm: "0" } ].each do |unconfirmed|
      delete PATH, params: { boss_names: unconfirmed }
      assert_response :unprocessable_content
      assert_select ".error-summary li", text: /Tick the box to confirm/
      assert_equal 3, BossName.count
    end
    delete PATH
    assert_response :unprocessable_content
    assert_equal 3, BossName.count
    assert_empty AdminAuditEvent.where(action: "boss_names_cleared")

    delete PATH, params: { boss_names: { confirm: "remove" } }
    assert_redirected_to PATH
    assert_equal "Removed all 3 names. New bosses are called \"Boss N\" until you add some.", flash[:notice]
    assert_empty names
    row = AdminAuditEvent.where(action: "boss_names_cleared").sole
    assert_equal({ "removed" => 3 }, row.metadata)
    assert_equal "BossSetting", row.subject_type

    delete PATH, params: { boss_names: { confirm: "remove" } } # nothing left: nothing to trail
    assert_equal "The list was already empty.", flash[:notice]
    assert_equal 1, AdminAuditEvent.where(action: "boss_names_cleared").count
    get PATH
    assert_select "section[aria-labelledby=remove-names-title]", 0
  end

  test "after a rejected save the heading counts the saved names, not the lines of the draft" do
    seed_names(*(1..33).map { |number| "Name #{number}" })
    as_admin
    save((1..33).map { |number| "Name #{number}" }.push("x" * 61).join("\n"))
    assert_response :unprocessable_content
    assert_select "h2", text: /The whole list \(33 names\)/
    assert_select "h2", text: /34 names/, count: 0
    assert_select "nav.admin-boss-tabs a", text: "Names (33)"
  end

  test "names with invisible or text-direction characters are refused by line number, and letters of any script and emoji are kept" do
    as_admin
    hidden = [ "zero\u200Bwidth", "join\u200C\u200Cer", "lead\u200C", "flip\u202Eme", "isolate\u2066x", "soft\u00ADhyphen", "mark\u200Fx", "tag\u{E0067}x", "blank\u3164", "bom\uFEFFx", "private\u{E000}x" ]
    hidden.each do |bad|
      save("Fine\n#{bad}")
      assert_response :unprocessable_content, bad.inspect
      assert_select ".error-summary li", text: /Line 2 is not saved: a name is 1 to 60 characters and has no control, invisible or text-direction characters/
      assert_empty names
    end
    patch PATH, params: { boss_names: { add: "flip\u202Eme" } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /no control, invisible or text-direction characters/

    save("Zoë the Ünhandled\nСэр Сегфолт\n空指针\nKevin \u{1F980}\nFamily \u{1F468}\u200D\u{1F469}\u200D\u{1F467}\nHeart \u2764\uFE0F\u200D\u{1F525}\n\u0645\u06CC\u200C\u062E\u0648\u0627\u0647\u0645")
    assert_redirected_to PATH
    assert_equal 7, BossName.count
  end

  test "a NUL byte in a name is a plain 422, never an error page" do
    as_admin
    patch PATH, params: { boss_names: { add: "Null\u0000byte" } }
    assert_response :unprocessable_content
    save("Null\u0000byte\nOther")
    assert_response :unprocessable_content
    assert_empty names
  end

  test "saving the same list again changes nothing and writes nothing" do
    seed_names("One", "Two")
    as_admin
    save("One\nTwo")
    assert_redirected_to PATH
    assert_equal "No change: 2 names in the list.", flash[:notice]
    assert_empty audit_rows
  end

  test "a line over 60 characters is a 422 that names the line number, not the text, and saves nothing" do
    seed_names("Existing")
    long = "x" * 61
    as_admin
    save("Fine one\n\n#{long}\nAnother\n#{'y' * 70}")
    assert_response :unprocessable_content
    assert_select ".error-summary li a[href='#boss_names_names']", text: /Lines 3 and 5 are not saved: a name is 1 to 60 characters/
    assert_not_includes response.body.gsub(/<textarea.*?<\/textarea>/m, ""), long, "the reason never repeats the text"
    assert_select "textarea", text: /Fine one\n\n#{long}\nAnother/, count: 1 # what was typed is kept for the next try
    assert_equal [ "Existing" ], names
    assert_empty audit_rows
  end

  test "exactly 60 characters is fine, and a control character makes the line refused" do
    as_admin
    save("z" * 60)
    assert_redirected_to PATH
    assert_equal [ "z" * 60 ], names

    save("Fine\nBad\u0001name")
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Line 2 is not saved/
    assert_equal [ "z" * 60 ], names

    save("Null\u0000byte")
    assert_response :unprocessable_content
    assert_equal [ "z" * 60 ], names
  end

  test "500 names are fine and 501 are refused, with nothing saved" do
    as_admin
    save((1..500).map { |number| "Name #{number}" }.join("\n"))
    assert_redirected_to PATH
    assert_equal 500, BossName.count

    save((1..501).map { |number| "Other #{number}" }.join("\n"))
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /up to 500 names and this one has 501/
    assert_equal 500, BossName.count
    assert_equal "Name 1", BossName.order(:id).first.name
  end

  test "a list over 30,000 characters is refused" do
    as_admin
    save(([ "a" * 60 ] * 480).join("\n")) # 480 repeats collapse to one name but the text is 29,000+ characters: still allowed
    assert_redirected_to PATH
    assert_equal 1, BossName.count

    save((1..60).map { |number| "#{number}#{'b' * 600}" }.join("\n"))
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /The list is too long: the limit is 30,000 characters/
    assert_equal 1, BossName.count
  end

  test "the audit row carries counts only, never a name" do
    seed_names("Old Name")
    as_admin
    save("Brand New Name\nAnother Fresh One")
    row = audit_rows.sole
    assert_equal({ "added" => 2, "removed" => 1, "total" => 2 }, row.metadata)
    assert_equal [ "BossSetting", BossSetting::ID ], [ row.subject_type, row.subject_id ]
    assert_equal users(:onboarded).id, row.actor_id
    assert_no_match(/Brand|Fresh|Old Name/, row.metadata.to_json)
  end

  test "a list changed by someone else while this admin typed is refused with their text kept" do
    seed_names("First")
    as_admin
    get PATH
    stale_version = version
    BossName.create!(name: "Added by the other admin")

    patch PATH, params: { boss_names: { names: "First\nMy long paste", version: stale_version } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Someone else changed the list/
    assert_select "textarea", text: /My long paste/
    assert_equal [ "Added by the other admin", "First" ], names

    patch PATH, params: { boss_names: { names: "First\nMy long paste" } } # no version at all is just as stale
    assert_response :unprocessable_content
    assert_equal 2, BossName.count
  end

  # --- add one ---

  test "one name can be added without touching the rest, and a repeat is only said to be there already" do
    seed_names("Alpha", "Beta")
    as_admin
    patch PATH, params: { boss_names: { add: "  Gamma   Ray " } }
    assert_redirected_to PATH
    assert_equal "Added to the list: 3 names now.", flash[:notice]
    assert_equal [ "Alpha", "Beta", "Gamma Ray" ], names
    assert_equal({ "added" => 1, "removed" => 0, "total" => 3 }, audit_rows.sole.metadata)

    patch PATH, params: { boss_names: { add: "gamma ray" } }
    assert_redirected_to PATH
    assert_equal "That name is already in the list.", flash[:notice]
    assert_equal 3, BossName.count
    assert_equal 1, audit_rows.size
  end

  test "adding a blank or an over-long name is refused and the list is untouched" do
    seed_names("Alpha")
    as_admin
    patch PATH, params: { boss_names: { add: "   " } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /Type the name to add/
    patch PATH, params: { boss_names: { add: "q" * 61 } }
    assert_response :unprocessable_content
    assert_select ".error-summary li", text: /A name is 1 to 60 characters and has no control, invisible or text-direction characters/
    assert_equal [ "Alpha" ], names
    assert_empty audit_rows
  end

  test "a rejected name from the add-one box puts the error and aria-invalid on that box only, and the whole-list box keeps the saved list" do
    seed_names("Alpha", "Beta")
    as_admin
    patch PATH, params: { boss_names: { add: "q" * 61 } }
    assert_response :unprocessable_content
    assert_select "input#boss_names_add[aria-invalid=true][value=?]", "q" * 61
    assert_select "textarea#boss_names_names[aria-invalid]", 0, "the whole-list box was never edited, so it is not the invalid one"
    assert_select "textarea#boss_names_names", text: /\A\s*Alpha\nBeta\s*\z/
    assert_no_match(/q{61}/, css_select("textarea#boss_names_names").to_s, "the rejected text never reaches the whole-list box")
    assert_select ".error-summary a[href='#boss_names_add']"

    patch PATH, params: { boss_names: { add: "   " } } # blank: the same box takes the error
    assert_select "input#boss_names_add[aria-invalid=true]"
    assert_select "textarea#boss_names_names[aria-invalid]", 0

    get PATH
    assert_select "[aria-invalid]", 0, "a fresh page has no error"
  end

  test "a rejected whole-list save still puts the error on the whole-list box and keeps what was typed" do
    seed_names("Alpha")
    as_admin
    save("Alpha\n#{'x' * 61}")
    assert_response :unprocessable_content
    assert_select "textarea#boss_names_names[aria-invalid=true]", text: /x{61}/
    assert_select "input#boss_names_add[aria-invalid]", 0
  end

  test "the remove-all copy says the only name for one and all N names for more, in the text, the tick box and the dialog" do
    seed_names("Solo")
    as_admin
    get PATH
    assert_select "section[aria-labelledby=remove-names-title] form[data-turbo-confirm=?]", "Remove the only name for good?"
    assert_select "#remove-names-title ~ form p", text: /the only name is deleted/
    assert_select "label.option", text: /Yes, remove the only name\z/
    assert_no_match(/all 1 name/, response.body)

    seed_names("Second", "Third", "Fourth", "Fifth")
    get PATH
    assert_select "#remove-names-title ~ form p", text: /all 5 names are deleted/
    assert_select "label.option", text: /Yes, remove all 5 names\z/
  end

  test "a request with no form at all is a 400, not a 500" do
    as_admin
    patch PATH, params: { other: "x" }
    assert_response :bad_request
  end

  # --- what the list does to bosses ---

  test "editing the list never renames a boss that exists, and the next boss is named from the new list" do
    seed_names("Old One")
    boss = make_boss(name: "Old One")
    as_admin
    save("Only Name Left")
    assert_equal "Old One", boss.reload.name

    Boss.transaction do
      Bosses::Chain.lock!
      at = Bosses::Chain.record_defeat(boss, at: Time.utc(2026, 11, 20))
      @next = Bosses::Spawn.after(boss, at: at)
    end
    assert_equal "Only Name Left", @next.name
  end

  test "an empty list gives 'Boss N' names" do
    as_admin
    get PATH
    assert_select "h2", text: /The whole list \(0 names\)/
    boss = make_boss(name: "Boss 1")
    Boss.transaction do
      Bosses::Chain.lock!
      at = Bosses::Chain.record_defeat(boss, at: Time.utc(2026, 11, 20))
      @next = Bosses::Spawn.after(boss, at: at)
    end
    assert_equal "Boss 2", @next.name
  end

  test "a form that is not a form, or has no text box, is a 400 and never empties the list or raises" do
    seed_names("Gary the Garbage Collector", "The Null Pointer")
    as_admin
    get PATH
    stale_free = version
    patch PATH, params: { boss_names: "oops" }
    assert_response :bad_request
    patch PATH, params: { boss_names: { names: [ "a", "b" ], version: stale_free } }
    assert_response :bad_request
    patch PATH, params: { boss_names: { version: stale_free } } # a crafted request without the text box would otherwise save an empty list
    assert_response :bad_request
    assert_equal [ "Gary the Garbage Collector", "The Null Pointer" ], names
    assert_empty audit_rows
  end

  test "an emptied text box (sent, but empty) leaves the list alone" do
    seed_names("Gary the Garbage Collector")
    as_admin
    save("")
    assert_response :unprocessable_content
    assert_equal [ "Gary the Garbage Collector" ], names
  end
end
