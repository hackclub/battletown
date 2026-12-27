module Shop
  module Options
    # What a player is told before and after ordering something that ships or has choices: the variant they get may not be the one they picked, and
    # duties are theirs. One text, so every page and every test reads the same words (plans/shop-options.md, 8.10). It is a promise about money, not just
    # copy: the owner reads the wording once before launch. Players are 13 to 18, so it stays short and plain.
    module Disclaimer
      TEXT = "The model or variant you receive may be different from the one you select, depending on what is available in your region. " \
             "We'll try to source items locally where we can, but you are responsible for any customs or import duties.".freeze
    end
  end
end
