require "test_helper"
require_relative "../../support/airtable_stub_helper"

# The row Airtable gets: exactly the agreed fields, the email read at push time, nothing else about the person.
class Nps::AirtableRowTest < ActiveSupport::TestCase
  include AirtableStubHelper

  def fields(push) = Nps::AirtableRow.fields(push, config: @config)

  test "a full answer is exactly these seven fields and no others" do
    push = queued_answer(score: 9, doing_well: "The boss fights are fun.", improve: "More shop items.")
    user = push.nps_response.user

    assert_equal({
      "fldWbHGO7UQUkYtYu" => 9,
      "fldzNjiMkRtN2V7Y0" => [ "rech8dLRbNGPINPAE" ],
      "fldylKfsw54T6Quvf" => user.email,
      "fldmmrs0b33yjhrCP" => "The boss fights are fun.",
      "fldcl0lviiqpaFfGZ" => "More shop items.",
      "fldXSYurztepXkeCc" => (NOW - 1.hour).iso8601(3),
      "fldfHBS1zukxXg9oK" => "battletown,bt-nps-#{push.push_key}"
    }, fields(push))
  end

  test "nothing else about the person goes: no name, Slack id, time zone, hours, ids" do
    user = User.create!(hca_uid: "ident!distinct", email: "distinct@example.com", display_name: "Zephyrine Quibble", slack_id: "U0DISTINCT1", time_zone: "Auckland")
    push = queued_answer(user)
    values = fields(push).values.flatten.map(&:to_s)
    sent = values.join(" ")

    [ "Zephyrine", "Quibble", "U0DISTINCT1", "Auckland", "ident!distinct" ].each { |value| assert_not_includes sent, value }
    # Ids are small numbers that sit inside any other value ("8" in a record id), so they are compared whole. The score is a small number
    # too (a row id of 9 is not a leak of a score of 9), so it is left out of this one comparison.
    ids_only = fields(push).except(@config.field(:score)).values.flatten.map(&:to_s)
    [ user.id, push.nps_response_id, push.id ].each { |id| assert_not_includes ids_only, id.to_s }
  end

  test "the email is read from the user when it is pushed: a changed address is the one that goes, and none is stored with the answer" do
    push = queued_answer
    assert_equal push.nps_response.user.email, fields(push)[@config.field(:email)]

    push.nps_response.user.update!(email: "new-address@example.com")
    assert_equal "new-address@example.com", fields(push.reload)[@config.field(:email)]
    assert_empty NpsResponse.column_names.grep(/email/)
  end

  test "a blank or unusable address leaves the key out and the answer still goes" do
    [ nil, "", "not an address" ].each do |address|
      push = queued_answer
      push.nps_response.user.update_columns(email: address)

      row = fields(push.reload)
      assert_not row.key?(@config.field(:email)), address.inspect
      assert_equal 9, row[@config.field(:score)]
    end
  end

  test "a zero (an older row) is sent as zero, and an answer that was not written (or was pruned) is left out" do
    push = queued_answer(score: 0, doing_well: nil, improve: "")
    row = fields(push)

    assert_equal 0, row[@config.field(:score)]
    assert_not row.key?(@config.field(:doing_well))
    assert_not row.key?(@config.field(:improve))
  end

  test "the legacy single comment is never sent" do
    push = queued_answer(doing_well: nil, improve: nil)
    push.nps_response.update_columns(comment: "an old comment")

    assert_not_includes fields(push.reload).values.map(&:to_s), "an old comment"
  end

  test "text that would turn into formatting arrives as typed" do
    cases = { "*bold* and _it_" => '\*bold\* and \_it\_', "a [link](x) `code`" => 'a \[link\](x) \`code\`', "# Heading" => '\# Heading',
              "1. first" => '1\. first', "- item" => '\- item', "plain words, even loud ones!" => "plain words, even loud ones!", "<b>x</b>" => '\<b\>x\</b\>' }
    cases.each do |typed, sent|
      assert_equal sent, Nps::AirtableRow.text(typed), typed
    end
  end

  test "a field with no mapping is left out and named as a gap, and the rest still goes" do
    gapped = @config.with(fields: @config.fields.except(:email, :marker))
    push = queued_answer

    row = Nps::AirtableRow.fields(push, config: gapped)
    assert_equal [ :email ], gapped.gaps
    assert_equal 5, row.size
    assert_not_includes row.keys, @config.field(:email)
    assert_not_includes row.keys, @config.field(:marker)
  end

  test "an empty mapping sends nothing at all, rather than inventing a field" do
    assert_equal({}, Nps::AirtableRow.fields(queued_answer, config: @config.with(fields: {})))
  end
end
