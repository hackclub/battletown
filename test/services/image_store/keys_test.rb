require "test_helper"

class ImageStoreKeysTest < ActiveSupport::TestCase
  test "a key is images/<kind>/<uuid>.webp, random, and says nothing about whose picture it is" do
    keys = 200.times.map { ImageStore::Keys.generate(:ship) }

    assert_equal 200, keys.uniq.size
    assert(keys.all? { |key| ImageStore::Keys.valid?(key) })
    assert(keys.all? { |key| key.match?(%r{\Aimages/ship/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\.webp\z}) })
    assert_equal %i[ship boss shop avatar], ImageStore::KINDS
    ImageStore::KINDS.each { |kind| assert_equal kind, ImageStore::Keys.kind_of(ImageStore::Keys.generate(kind)) }
  end

  test "valid? rejects traversal, uppercase, the wrong kind or extension, a prefix and anything that is not a String" do
    uuid = SecureRandom.uuid
    [ "../images/ship/#{uuid}.webp", "images/ship/../../#{uuid}.webp", "images/Ship/#{uuid}.webp", "images/ship/#{uuid.upcase}.webp", "images/other/#{uuid}.webp",
      "images/ship/#{uuid}.png", "images/ship/#{uuid}.webp.exe", "staging/images/ship/#{uuid}.webp", "images/ship/#{uuid}.webp\n", "images/ship/#{uuid}", "_check/#{uuid}.txt",
      "images/ship/12345.webp", "", nil, 42, :symbol ].each { |key| assert_not ImageStore::Keys.valid?(key), key.inspect }
    assert_nil ImageStore::Keys.kind_of("nope")
    assert_raises(ArgumentError) { ImageStore::Keys.generate(:nope) }
  end

  test "the database constraints use the same format as Ruby" do
    sql = ImageStore::Keys::FORMAT.source.delete_prefix("\\A").delete_suffix("\\z").gsub("\\h", "[0-9a-f]").gsub("\\.", "\\.")
    constraint = ActiveRecord::Base.connection.check_constraints("r2_deletions").find { |check| check.name == "r2_deletions_object_key_check" }.expression
    assert_includes constraint.gsub("::text", ""), sql

    migration = File.read(Rails.root.join("db/migrate/20261202171100_add_r2_storage_to_images.rb"))
    assert_includes migration, "^#{sql}$", "the migration's regex drifted from ImageStore::Keys::FORMAT"
    options = File.read(Rails.root.join("db/migrate/20261209070100_add_picture_to_shop_options.rb"))
    assert_includes options, "^#{sql}$", "the shop option pictures' regex drifted from ImageStore::Keys::FORMAT"
    constraint = ActiveRecord::Base.connection.check_constraints("shop_options").find { |check| check.name == "shop_options_image_storage_key_check" }.expression
    assert_includes constraint.gsub("::text", ""), sql

    uuid = SecureRandom.uuid
    good = "images/boss/#{uuid}.webp"
    bad = [ "images/boss/#{uuid.upcase}.webp", "images/x/#{uuid}.webp", "images/boss/#{uuid}.png", "x/images/boss/#{uuid}.webp", "images/boss/#{uuid}.webp\n" ]
    assert_equal [ good ], [ good ].select { |key| ActiveRecord::Base.connection.select_value("SELECT #{ActiveRecord::Base.connection.quote(key)} ~ '^#{sql}$'") }
    bad.each do |key|
      assert_equal ImageStore::Keys.valid?(key), ActiveRecord::Base.connection.select_value("SELECT #{ActiveRecord::Base.connection.quote(key)} ~ '^#{sql}$'"), key.inspect
    end
  end
end
