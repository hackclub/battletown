require "test_helper"

class BossNameTest < ActiveSupport::TestCase
  test "a name is squished and kept" do
    name = BossName.create!(name: "  Sir   Segfault\nthe  Unhandled ")
    assert_equal "Sir Segfault the Unhandled", name.reload.name
  end

  test "a name is 1 to 60 characters" do
    assert_not BossName.new(name: "").valid?
    assert_not BossName.new(name: "   ").valid?
    assert BossName.new(name: "x" * 60).valid?
    assert_not BossName.new(name: "x" * 61).valid?
  end

  test "names are unique ignoring case and spacing, in the model and the database" do
    BossName.create!(name: "The Null Pointer")
    assert_not BossName.new(name: "the null pointer").valid?
    assert_not BossName.new(name: "THE   NULL POINTER").valid?
    assert_includes BossName.new(name: "the null pointer").tap(&:valid?).errors[:name], "is already in the list"
    assert_raises(ActiveRecord::RecordNotUnique) do
      BossName.transaction(requires_new: true) { BossName.insert_all!([ { name: "the NULL pointer", created_at: Time.current, updated_at: Time.current } ]) }
    end
  end

  test "the database refuses an empty or over-long name" do
    assert_raises(ActiveRecord::StatementInvalid) do
      BossName.transaction(requires_new: true) { BossName.insert_all!([ { name: "  ", created_at: Time.current, updated_at: Time.current } ]) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      BossName.transaction(requires_new: true) { BossName.insert_all!([ { name: "x" * 61, created_at: Time.current, updated_at: Time.current } ]) }
    end
  end

  test "the list is alphabetical ignoring case" do
    %w[banana Cherry apple].each { |name| BossName.create!(name: name) }
    assert_equal %w[apple banana Cherry], BossName.alphabetical.pluck(:name)
  end

  test "a boss copies its name, so deleting a name never touches a boss" do
    name = BossName.create!(name: "Blobfish Bob")
    boss = Boss.create!(name: name.name, hp: 500, hp_per_hour_milli: 10_000, number: 1, spawned_at: Time.current)
    name.destroy!
    assert_equal "Blobfish Bob", boss.reload.name
  end

  test "it holds no reference to a person" do
    assert_equal %w[created_at id name updated_at], BossName.column_names.sort
  end

  test "config/boss_names.yml is a list of about thirty valid, distinct names that can all go into the table as they are" do
    defaults = YAML.load_file(Rails.root.join("config/boss_names.yml")).fetch("names")
    assert_operator defaults.size, :>=, 30
    assert_equal defaults.size, defaults.map { |name| name.squish.downcase }.uniq.size, "no two the same ignoring case"
    defaults.each do |name|
      assert_equal name.squish, name, "#{name.inspect} has stray spacing"
      assert BossName.new(name: name).valid?, "#{name.inspect} is not a valid name"
    end
    assert_difference("BossName.count", defaults.size) { defaults.each { |name| BossName.create!(name: name) } }
  end

  test "invisible, control and text-direction characters are refused, and a NUL never reaches the database" do
    [ "zero\u200Bwidth", "word\u2060joiner", "mark\u200Ex", "mark\u200Fx", "flip\u202Eme", "isolate\u2066x", "soft\u00ADhyphen", "tag\u{E0067}x", "blank\u3164", "bom\uFEFFx", "nul\u0000byte", "bell\u0007" ].each do |bad|
      name = BossName.new(name: bad)
      assert_not name.valid?, bad.inspect # a NUL must not make the uniqueness query raise ArgumentError
      assert_includes name.errors[:name], "can't contain control, invisible or text-direction characters"
      assert_not name.save
    end
    assert_equal 0, BossName.count
  end

  test "letters of any script, accents and emoji (joined ones too) are kept" do
    [ "Zoë the Ünhandled", "Сэр Сегфолт", "空指针", "Kevin \u{1F980}", "Family \u{1F468}\u200D\u{1F469}\u200D\u{1F467}", "Heart \u2764\uFE0F\u200D\u{1F525}", "Wave \u{1F44B}\u{1F3FD}" ].each do |good|
      assert BossName.new(name: good).valid?, good.inspect
    end
  end

  test "a zero-width non-joiner or joiner inside a Persian, Arabic or Indic word, or an emoji sequence, is kept" do
    persian = "\u0645\u06CC\u200C\u062E\u0648\u0627\u0647\u0645" # می‌خواهم
    [ persian, "\u0628\u0631\u0646\u0627\u0645\u0647\u200C\u0647\u0627 \u0628\u0632\u0631\u06AF", "\u0915\u094D\u200D\u0937 boss", "\u0D28\u0D4D\u200C\u0D28",
      "Gopher \u{1F468}\u200D\u{1F4BB}", "Pride \u{1F3F3}\uFE0F\u200D\u{1F308}" ].each do |good|
      assert BossName.new(name: good).valid?, good.inspect
    end
    assert BossName.create!(name: persian).persisted?, "and it is stored as typed"
    assert_includes BossName.last.name, "\u200C"
  end

  test "a joiner at the start or end, doubled, next to a space or on nothing visible is refused" do
    persian = "\u0645\u06CC\u200C\u062E"
    [ "\u200Dleading", "\u200Cleading", "trailing\u200D", "trailing\u200C", "#{persian}\u200C", "\u200C#{persian}", "a\u200C\u200Db", "a\u200C\u200Cb",
      "a\u200D\u200Db", "a \u200Cb", "a\u200C b", "a\u200D\u200Bb", "a\u200C\uFEFFb", "1\u200C2", "!\u200Cb", "\u{1F468}\u200D", "\u200D\u{1F468}",
      "\u{1F468}\u200D\u200D\u{1F469}", "\u200C", "\u200D\u200D" ].each do |bad|
      assert_not BossName.new(name: bad).valid?, bad.inspect
    end
  end

  test "a name of only marks draws nothing and is refused, but a letter with an accent is fine" do
    [ "\uFE0F", "\u0301\u0302", "\u0301 \u0301" ].each do |bad|
      name = BossName.new(name: bad)
      assert_not name.valid?, bad.inspect
      assert_includes name.errors[:name], "can't contain control, invisible or text-direction characters"
    end
    assert BossName.new(name: "e\u0301").valid?
  end
end
