require "test_helper"

class ShortLinkTest < ActiveSupport::TestCase
  def build(**attrs) = ShortLink.new({ slug: "poster", utm_source: "poster", utm_medium: "flyer", utm_campaign: "launch" }.merge(attrs))

  test "a plain link is valid, with the landing page as default destination" do
    link = build
    assert link.valid?, link.errors.full_messages.to_sentence
    assert_equal "/", link.destination_path
    assert link.active
    assert_equal 0, link.clicks_count
  end

  test "the slug is lowercased and trimmed" do
    link = build(slug: " /Poster ")
    assert link.valid?
    assert_equal "poster", link.slug
  end

  test "bad slug formats are refused" do
    [ "", "has space", "under_score", "dot.dot", "a/b", "-lead", "x" * 33, "é" ].each do |slug|
      assert_not build(slug: slug).valid?, "#{slug.inspect} should be refused"
    end
  end

  test "reserved slugs are refused: every top-level route segment, referral slugs and static names" do
    %w[dashboard shop onboarding admin up manifest auth settings players projects ships api dev profile logout
       privacy terms docs team merch plinko feedback email sign-in boss bosses assets rails robots].each do |slug|
      link = build(slug: slug)
      assert_not link.valid?, "#{slug} should be reserved"
      assert link.errors.include?(:slug), slug
    end
    Referral.all.each { |referral| assert_not build(slug: referral.slug).valid?, "#{referral.slug} is a referral source" }
  end

  test "reserved words cover every first segment in the router" do
    segments = Rails.application.routes.routes.filter_map { |r| r.path.spec.to_s.delete_prefix("/").split(%r{[/(.]}, 2).first }.grep(/\A[a-z0-9_-]+\z/)
    assert_empty segments - ShortLink.reserved_slugs
  end

  test "slugs are unique" do
    build.save!
    duplicate = build(utm_source: "other")
    assert_not duplicate.valid?
    assert duplicate.errors.include?(:slug)
  end

  test "source, medium and campaign are required, and tags use a safe alphabet and length" do
    assert_not build(utm_source: nil).valid?
    assert_not build(utm_medium: "").valid?
    assert_not build(utm_campaign: nil).valid?
    assert_not build(utm_source: "a b").valid?
    assert_not build(utm_source: "a&utm_x=1").valid?
    assert_not build(utm_source: "x" * 33).valid?
    assert_not build(utm_campaign: "x" * 41).valid?
    assert build(utm_content: "top-banner", utm_term: "boss_week").valid?
    assert_not build(utm_content: "x" * 61).valid?
  end

  test "the destination must be a path on this site, never an open redirect" do
    [ "https://evil.example", "//evil.example", "///evil.example", "/\\evil.example", "evil.example", "javascript:alert(1)", "/a b", "/x?y=1", "/x#y", "http:/evil", "" ].each do |path|
      link = build(destination_path: path)
      next if path.empty? # blank falls back to "/"

      assert_not link.valid?, "#{path.inspect} should be refused"
    end
    assert build(destination_path: "/shop").valid?
    assert build(destination_path: "/").valid?
  end

  test "redirect_path appends the tags to the destination" do
    link = build(destination_path: "/shop", utm_content: "top")
    link.valid?
    assert_equal "/shop?utm_source=poster&utm_medium=flyer&utm_campaign=launch&utm_content=top", link.redirect_path
  end

  test "known_values lists the typed tag values, for the analytics reader" do
    build(utm_source: "zine").save!
    assert_includes ShortLink.known_values(:utm_source), "zine"
    assert_empty ShortLink.known_values(:slug)
  end
end
