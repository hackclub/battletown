require "json"
require "base64"

module Ships
  module Warnings
    class BaseSource
      attr_reader :owner, :name

      def initialize(owner:, name:, window_from:, as_of:)
        @owner = owner
        @name = name
        @window_from = window_from
        @as_of = as_of
        @memo = {}
      end

      def memo(key) = @memo.key?(key) ? @memo[key] : (@memo[key] = yield)

      def parse(body)
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
