module Dashboard
  # What the commit marks need to know, nothing more: whether commit checking is on at all, how many commits were found today (the player's local
  # day, on the active project's repo) and which marks they skipped today. Mark k (at k hours of coding) is satisfied by k commits or a skip.
  CommitProgress = Data.define(:enabled, :count, :skipped) do
    def satisfied?(mark) = !enabled || count >= mark || skipped.include?(mark)

    def self.off = new(enabled: false, count: 0, skipped: [])
  end
end
