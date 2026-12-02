require "base64"
require "json"

# Checks that a raw column value (read with SQL, not through the model) is Active Record Encryption's ciphertext of `plain` rather than `plain` itself.
#
# Looking for the plain text inside the stored string is not enough for a short value: the string is JSON around base64 of random bytes (a
# fresh IV every time), and "EX" or "ON" turns up in 80 random base64 characters about one run in fifty. So the value must be the encryption's
# envelope, and the plain text is looked for in the decoded payload (the ciphertext bytes), never in the base64 text.
module CiphertextHelper
  def assert_ciphertext(plain, stored, label = "the column")
    assert_not_equal plain, stored, "#{label} is stored as ciphertext"
    envelope = begin
      JSON.parse(stored.to_s)
    rescue JSON::ParserError
      nil
    end
    assert envelope.is_a?(Hash) && envelope["p"].is_a?(String) && envelope["h"].is_a?(Hash) && envelope["h"]["iv"].present?,
           "#{label} holds Active Record Encryption's payload, not text"
    payload = Base64.decode64(envelope["p"])
    assert_not_equal plain.to_s.b, payload, "#{label} does not hold the plain text"
    assert_not_includes payload, plain.to_s.b, "#{label} does not contain the plain text"
  end
end
