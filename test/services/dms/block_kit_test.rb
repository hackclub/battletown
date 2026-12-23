require "test_helper"

# Block Kit pasted into a variant (Dms::BlockKit): reading it, filling it in, the notification text taken from it, wiring its buttons, and what is refused.
class Dms::BlockKitTest < ActiveSupport::TestCase
  SECTION = { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "Hi *{name}*" } }.freeze

  def parse(text) = Dms::BlockKit.parse(text)

  test "reads what Block Kit Builder copies, ignoring other top-level keys, or a bare list" do
    assert_equal [ [ SECTION ], nil ], parse(JSON.generate({ blocks: [ SECTION ], attachments: [] }))
    assert_equal [ [ SECTION ], nil ], parse(JSON.generate([ SECTION ]))
  end

  test "blank text or an empty list is no Block Kit, and anything else is refused in plain words" do
    assert_equal [ nil, nil ], parse("  \n")
    assert_equal [ nil, nil ], parse('{"blocks": []}')
    blocks, error = parse('{"blocks": [ {"type": "divider",} ]}')
    assert_nil blocks
    assert_match(/\AThat is not valid JSON: /, error)
    assert_equal [ nil, 'Block Kit must be a list of blocks or {"blocks": [...]}' ], parse('{"type": "section"}')
    assert_equal [ nil, 'Block Kit must be a list of blocks or {"blocks": [...]}' ], parse('"hello"')
  end

  test "variables lists every {name} in any string, once" do
    blocks = [ SECTION, { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "Go {name}" }, "url" => "{ship_url}?p={project_name}" } ] } ]
    assert_equal %w[name ship_url project_name], Dms::BlockKit.variables(blocks)
  end

  test "render escapes a value by where it sits: mrkdwn text, plain text, or an address" do
    blocks = [ SECTION,
               { "type" => "header", "text" => { "type" => "plain_text", "text" => "For {name}" } },
               { "type" => "image", "image_url" => "https://img.example/{name}.png", "alt_text" => "{name}" },
               { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "Go" }, "url" => "{ship_url}" } ] } ]
    out = Dms::BlockKit.render(blocks, { name: "<b>&Co", ship_url: "https://x.example/s?a=1&b=2" })
    assert_equal "Hi *&lt;b&gt;&amp;Co*", out[0]["text"]["text"]
    assert_equal "For <b>&Co", out[1]["text"]["text"]
    assert_equal "https://img.example/%3Cb%3E%26Co.png", out[2]["image_url"]
    assert_equal "<b>&Co", out[2]["alt_text"]
    assert_equal "https://x.example/s?a=1&b=2", out[3]["elements"][0]["url"], "a variable ending in _url is a whole address"
    assert_equal "Hi *{name}*", blocks[0]["text"]["text"], "the pasted blocks are not changed"
  end

  test "render percent-encodes a value in any address key, so a player cannot move a video's link to another host" do
    video = { "type" => "video", "title" => { "type" => "plain_text", "text" => "{project_name}" }, "title_url" => "https://{project_name}.example.com/watch",
              "video_url" => "https://v.example/embed?p={project_name}", "thumbnail_url" => "https://v.example/{project_name}.png", "alt_text" => "a" }
    out = Dms::BlockKit.render([ video ], { project_name: "evil.com/x&admin=1#" }).sole
    assert_equal "https://evil.com%2Fx%26admin%3D1%23.example.com/watch", out["title_url"]
    assert URI.parse(out["title_url"]).host.end_with?(".example.com"), "the host stays the author's"
    assert_equal "https://v.example/embed?p=evil.com%2Fx%26admin%3D1%23", out["video_url"]
    assert_equal "https://v.example/evil.com%2Fx%26admin%3D1%23.png", out["thumbnail_url"]
    assert_equal "evil.com/x&admin=1#", out["title"]["text"]
  end

  test "render is nil when any variable has no value; an empty string is a value" do
    assert_nil Dms::BlockKit.render([ SECTION ], {})
    assert_nil Dms::BlockKit.render([ SECTION ], { name: nil })
    assert_equal "Hi **", Dms::BlockKit.render([ SECTION ], { name: "" })[0]["text"]["text"]
  end

  test "fallback_text is the first readable words, squished per line" do
    header = { "type" => "header", "text" => { "type" => "plain_text", "text" => "  Big   news  " } }
    assert_equal "Big news", Dms::BlockKit.fallback_text([ { "type" => "divider" }, header, SECTION ])
    fields = { "type" => "section", "fields" => [ { "type" => "mrkdwn", "text" => "*Hours*" }, { "type" => "plain_text", "text" => "5" } ] }
    assert_equal "*Hours*\n5", Dms::BlockKit.fallback_text([ fields ])
    rich = { "type" => "rich_text", "elements" => [ { "type" => "rich_text_section", "elements" => [ { "type" => "text", "text" => "Hello " }, { "type" => "text", "text" => "{name}", "style" => { "bold" => true } } ] },
                                                    { "type" => "rich_text_list", "style" => "bullet", "elements" => [ { "type" => "rich_text_section", "elements" => [ { "type" => "text", "text" => "one" } ] } ] } ] }
    assert_equal "Hello {name}\none", Dms::BlockKit.fallback_text([ rich ])
    context = { "type" => "context", "elements" => [ { "type" => "image", "image_url" => "https://x.example/a.png", "alt_text" => "a" }, { "type" => "mrkdwn", "text" => "small print" } ] }
    assert_equal "small print", Dms::BlockKit.fallback_text([ context ])
    assert_equal "", Dms::BlockKit.fallback_text([ { "type" => "divider" } ])
    long = { "type" => "section", "text" => { "type" => "plain_text", "text" => "x" * 4000 } }
    assert_equal DmVariant::BODY_MAX, Dms::BlockKit.fallback_text([ long ]).length
  end

  test "wire tracks url buttons by their order and sends the others' presses to the engine with the send's token" do
    send = DmSend.new(token: "t" * 24)
    link = ->(url) { { "type" => "button", "text" => { "type" => "plain_text", "text" => "Open" }, "url" => url, "action_id" => "mine" } }
    blocks = [ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "x" }, "accessory" => link.call("https://a.example") },
               { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "Yes" }, "action_id" => "yes", "value" => "7" },
                                                      link.call("https://b.example"),
                                                      { "type" => "button", "text" => { "type" => "plain_text", "text" => "No" } } ] } ]
    wired = Dms::BlockKit.wire(blocks, send, "cheer")
    accessory = wired[0]["accessory"]
    yes, second, no = wired[1]["elements"]
    assert_equal [ Notifications::Links.dm_block_click(send.token, 0), "dm:cheer:blink0" ], [ accessory["url"], accessory["action_id"] ]
    assert_equal [ Notifications::Links.dm_block_click(send.token, 1), "dm:cheer:blink1" ], [ second["url"], second["action_id"] ]
    assert_equal "/m/#{send.token}?k=1", URI(second["url"]).request_uri
    assert_equal [ "dm:cheer:yes", { "t" => send.token, "v" => "7" } ], [ yes["action_id"], JSON.parse(yes["value"]) ]
    assert_equal [ "dm:cheer:block1", { "t" => send.token, "v" => nil } ], [ no["action_id"], JSON.parse(no["value"]) ]
    assert_equal "https://a.example", blocks[0]["accessory"]["url"], "the blocks given are not changed"
    assert_equal %w[https://a.example https://b.example], Dms::BlockKit.url_buttons(blocks).map { |button| button["url"] }
  end

  test "wire keeps a url button that a variable left empty a tracked link, never an action button with an empty url" do
    send = DmSend.new(token: "t" * 24)
    blocks = [ { "type" => "actions", "elements" => [ { "type" => "button", "text" => { "type" => "plain_text", "text" => "Open" }, "url" => "{link}" } ] } ]
    button = Dms::BlockKit.wire(Dms::BlockKit.render(blocks, { link: "" }), send, "cheer").sole["elements"].sole
    assert_equal [ Notifications::Links.dm_block_click(send.token, 0), "dm:cheer:blink0" ], button.values_at("url", "action_id")
    assert_not button.key?("value")
  end

  test "problems: a button with no url is refused unless the press is one the engine answers for this message" do
    button = ->(action_id, value = nil) { { "type" => "button", "text" => { "type" => "plain_text", "text" => "Click Me" }, "action_id" => action_id, "value" => value }.compact }
    actions = ->(*elements) { [ { "type" => "actions", "elements" => elements } ] }
    assert_equal [ 'has a button with no url ("Click Me"), and nothing answers it in a DM: give it a url' ], Dms::BlockKit.problems(actions.call(button.call("button-action", "click_me_123")))
    assert_equal 1, Dms::BlockKit.problems(actions.call(button.call(nil))).size
    assert_empty Dms::BlockKit.problems(actions.call(button.call("later"), button.call("keep_alerts")))
    assert_empty Dms::BlockKit.problems(actions.call(button.call("confirm_1", "0"), button.call("none")), key: "project_link")
    assert_equal 2, Dms::BlockKit.problems(actions.call(button.call("confirm_1", "0"), button.call("none")), key: "cheer").size
    assert_empty Dms::BlockKit.problems(actions.call(button.call("unsubscribe")), key: "intro")
    assert_equal [ 'has a button value longer than 1900 characters ("Click Me")' ], Dms::BlockKit.problems(actions.call(button.call("later", "x" * 1_901)))
  end

  test "problems: a list of typed blocks, at most 40, not too long, and nothing a DM cannot answer" do
    assert_empty Dms::BlockKit.problems([ SECTION, { "type" => "divider" } ])
    assert_equal [ "must be a list of blocks" ], Dms::BlockKit.problems({ "type" => "section" })
    assert_includes Dms::BlockKit.problems([ SECTION, { "text" => "x" } ]), 'block 2 needs a "type"'
    assert_includes Dms::BlockKit.problems([ SECTION, "divider" ]), 'block 2 needs a "type"'
    assert_match(/at most 40 blocks/, Dms::BlockKit.problems(Array.new(41) { { "type" => "divider" } }).sole)
    assert_match(/too long/, Dms::BlockKit.problems([ { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "x" * 30_001 } } ]).sole)
    select = { "type" => "actions", "elements" => [ { "type" => "static_select", "options" => [] } ] }
    assert_equal [ "has a static_select, but nothing answers it in a DM: use a button instead" ], Dms::BlockKit.problems([ select ])
    overflow = { "type" => "section", "text" => { "type" => "mrkdwn", "text" => "x" }, "accessory" => { "type" => "overflow", "options" => [] } }
    assert_match(/overflow/, Dms::BlockKit.problems([ overflow ]).sole)
    input = { "type" => "input", "label" => { "type" => "plain_text", "text" => "Name" }, "element" => { "type" => "plain_text_input" } }
    assert_equal 2, Dms::BlockKit.problems([ input ]).size
    assert_match(/input block, which only works in a form/, Dms::BlockKit.problems([ input ]).first)
  end

  test "a variant reads its Block Kit box, keeps what was typed, and lists every problem as its errors" do
    message = DmMessage.create!(key: "blockcheck", name: "B", trigger: "scheduled")
    variant = message.variants.new(label: "a", body: "Hi", blocks_json: JSON.generate({ blocks: [ SECTION ] }))
    assert variant.valid?, variant.errors.full_messages.inspect
    assert_equal [ SECTION ], variant.blocks
    variant.save!
    assert_equal [ SECTION ], JSON.parse(DmVariant.find(variant.id).blocks_json), "the saved blocks are shown again as JSON (jsonb may reorder the keys)"

    variant.blocks_json = "{oops"
    assert_nil variant.blocks
    assert_equal "{oops", variant.blocks_json
    assert_not variant.valid?
    assert_match(/\ABlock Kit could not be read\. That is not valid JSON/, variant.errors.full_messages.sole)

    variant.blocks_json = JSON.generate([ { "type" => "actions", "elements" => [ { "type" => "datepicker" } ] } ])
    assert_not variant.valid?
    assert_equal [ "Block Kit has a datepicker, but nothing answers it in a DM: use a button instead" ], variant.errors.full_messages

    variant.blocks_json = ""
    assert_nil variant.blocks
    assert variant.valid?
  end

  test "a variant whose Block Kit has no words still needs its notification text, and says so" do
    message = DmMessage.create!(key: "blockwords", name: "B", trigger: "scheduled")
    variant = message.variants.new(label: "a", body: "", blocks: [ { "type" => "image", "image_url" => "https://x.example/a.png", "alt_text" => "a cat" } ])
    assert_not variant.valid?
    assert_equal [ "Message text is needed: the Block Kit has no words to take the notification text from" ], variant.errors.full_messages
    variant.blocks = nil
    assert_not variant.valid?
    assert_equal [ "Message text can't be blank" ], variant.errors.full_messages
  end

  test "a variant with Block Kit is only renderable when the blocks can be filled in" do
    variant = DmVariant.new(body: "Hi", buttons: [], blocks: [ SECTION ])
    assert variant.renderable?({ "name" => "Sam" })
    assert_not variant.renderable?({})
  end
end
