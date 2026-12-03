module Hca
  # GET /api/v1/me with a one-time access token, reduced to the person's saved addresses (identity.addresses[] and nothing else
  # of the response is read, kept or returned). Raises Hca::LookupError with a code (see Hca::LookupError); the token and the
  # response are never logged and never put in an error.
  #
  #   result = Hca::Me.addresses(token)   # => Hca::Me::Result(addresses: [Hca::Address, ...], skipped: 0)
  #
  # `skipped` counts addresses that came back but could not be used (no street, city, name or a real country).
  #
  # `identity` is the second reader, for the push of approved ships to the YSWS submission base (UnifiedYsws::Push): the name, the primary email,
  # the birthday and the primary address, which the current sign-in scopes return (`basic_info` brings first_name, last_name, primary_email and
  # birthday; `address` brings addresses). Nothing else of the response is read: not the phone number, the Slack id or the verification fields.
  # The result lives in memory for one push and is never stored, logged or put in an error.
  #
  #   identity = Hca::Me.identity(token)  # => Hca::Me::Identity(first_name:, last_name:, email:, birthday:, address:) (any of them may be nil)
  class Me
    MAX_ADDRESSES = 20
    NAME_MAX = 100
    Result = Data.define(:addresses, :skipped)
    # `birthday` is a Date; `address` the primary Hca::Address (or the only one), nil when there is none that could take a parcel.
    Identity = Data.define(:first_name, :last_name, :email, :birthday, :address) do
      # The values never reach a log or an error page by accident.
      def inspect = "#<Hca::Me::Identity>"
      alias_method :to_s, :inspect
    end

    def self.addresses(token, http: Http.new) = new(http: http).addresses(token)

    def self.identity(token, http: Http.new) = new(http: http).identity(token)

    def initialize(http:)
      @http = http
    end

    def addresses(token)
      parse(fetch(token))
    end

    def identity(token)
      data = fetch(token)
      raise LookupError, :bad_response unless data.is_a?(Hash) && data["identity"].is_a?(Hash)

      raw = data["identity"]
      addresses = Array(raw["addresses"]).first(MAX_ADDRESSES).filter_map { |entry| Address.from_hca(entry) }
      Identity.new(first_name: Address.clean(raw["first_name"], NAME_MAX), last_name: Address.clean(raw["last_name"], NAME_MAX),
                   email: email(raw["primary_email"]), birthday: birthday(raw["birthday"]),
                   address: addresses.find(&:primary) || (addresses.first if addresses.one?))
    end

    private

    # The parsed body of GET /api/v1/me, or a LookupError with a code.
    def fetch(token)
      raise LookupError, :unauthorized if token.blank?

      response = @http.get("/api/v1/me", token: token)
      case response.status
      when 200 then JSON.parse(response.body)
      when 401 then raise LookupError, :unauthorized
      when 403, 404 then raise LookupError, :not_available
      when 429, 500..599 then raise LookupError, :unavailable
      else raise LookupError, :bad_response
      end
    rescue JSON::ParserError, EncodingError
      raise LookupError, :bad_response
    end

    def email(value)
      address = value.to_s.strip
      address if address.length.between?(3, 254) && address.match?(URI::MailTo::EMAIL_REGEXP)
    end

    def birthday(value)
      date = Date.iso8601(value.to_s.first(10))
      date if date.between?(Date.new(1900, 1, 1), Date.current)
    rescue Date::Error, ArgumentError
      nil
    end

    def parse(data)
      raise LookupError, :bad_response unless data.is_a?(Hash) && data["identity"].is_a?(Hash)

      raw = data["identity"]["addresses"]
      if raw.nil?
        # No `addresses` key: Hack Club Auth leaves it out when the grant lacks the `address` scope (or when there are none).
        scopes = data["scopes"]
        raise LookupError, :not_available if scopes.is_a?(Array) && scopes.exclude?("address")

        raw = []
      end
      raise LookupError, :bad_response unless raw.is_a?(Array)

      list = raw.first(MAX_ADDRESSES).map { |entry| Address.from_hca(entry) }
      Result.new(addresses: list.compact.sort_by { |address| address.primary ? 0 : 1 }, skipped: list.count(&:nil?) + [ raw.size - MAX_ADDRESSES, 0 ].max)
    rescue JSON::ParserError, EncodingError
      raise LookupError, :bad_response
    end
  end
end
