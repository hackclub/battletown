# Text that rides back in flash[:typed] lives in the 4 KB cookie session, which counts bytes, not characters ("😀" is 4 bytes), so every cap here is in
# bytes and the whole payload of one refusal is held to BUDGET bytes, leaving room for encryption, base64 and the alert text.
module TypedFlash
  BUDGET = 1000

  # At most `max` bytes of `text`, never cutting a character in half.
  def self.bytes(text, max)
    text = text.to_s.scrub("")
    return text if text.bytesize <= max

    cut = text.byteslice(0, [ max, 0 ].max).scrub("")
    cut.valid_encoding? ? cut : ""
  end
end
