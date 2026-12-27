module ImageStore
  # Object keys: opaque and random, images/<kind>/<uuid>.webp. Never a user id, ship id, name or file name, so a key says nothing about whose picture
  # it is (only the image tables can tie it to a row). R2_PREFIX is added and removed inside the client: the database never holds it.
  module Keys
    FORMAT = %r{\Aimages/(ship|boss|shop|avatar)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.webp\z}

    module_function

    def generate(kind)
      raise ArgumentError, "unknown image kind #{kind.inspect}" unless KINDS.include?(kind.to_sym)

      "images/#{kind}/#{SecureRandom.uuid}.webp"
    end

    def valid?(key) = key.is_a?(String) && key.match?(FORMAT)

    def kind_of(key) = (key[FORMAT, 1].to_sym if valid?(key))
  end
end
