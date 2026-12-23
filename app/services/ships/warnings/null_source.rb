require "json"
require "base64"

module Ships
  module Warnings
    class NullSource
      def host = nil
      def repo_state = nil
      def commits = nil
      def readme = nil
      def tree = nil
      def release_by_tag(_tag) = nil
      def latest_release = nil
      def releases = nil
    end

    # Shared bookkeeping: memoizes each answer once.
  end
end
