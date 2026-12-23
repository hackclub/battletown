module Shop
  module Options
    # The only reader of what a request says about choices (`params[:options]`). Accepts nothing but a flat Hash of short keys to short keys (or ""
    # for "no choice"); anything else is refused with a friendly error instead of being dropped (a dropped choice would place the order without it)
    # or reaching the database (an array or a nested hash would be a 500).
    module Params
      module_function

      # nil or blank -> {}. A Hash or ActionController::Parameters of String keys (as lower-case words) to "" or a key -> Hash<String, String>.
      # Raises Shop::OptionsMalformed for an array, a nested hash, a number, a bad key or value, or more than MAX_GROUPS_PER_ITEM entries.
      def parse(raw)
        raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
        case raw
        when nil then {}
        when String then raw.empty? ? {} : raise(OptionsMalformed)
        when Hash then pairs(raw)
        else raise OptionsMalformed
        end
      end

      def pairs(hash)
        raise OptionsMalformed if hash.size > MAX_GROUPS_PER_ITEM

        hash.to_h do |key, value|
          key = key.to_s if key.is_a?(Symbol)
          raise OptionsMalformed unless key.is_a?(String) && value.is_a?(String) && key.match?(KEY_FORMAT) && (value.empty? || value.match?(KEY_FORMAT))

          [ key, value ]
        end
      end
      private_class_method :pairs
    end
  end
end
