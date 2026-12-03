module ImageStore
  # The one line a maintenance task prints, and the integers it records in its JobRun: field=value pairs of counts and state words, nothing else
  # (a Result is built only from counts, so there is no key, id, bucket or account to leak, and this refuses anything that is not a count or a word).
  module Report
    module_function

    # "r2:backfill DRY RUN table=shop_items to_move=3 bytes=1200"; a nil field (one that does not apply to this table) is left out and a
    # true/false becomes 1/0.
    def line(task, mode, result, only: nil)
      fields = result.to_h.except(:applied)
      fields = fields.slice(*only) if only
      pairs = fields.filter_map do |name, value|
        next if value.nil?

        value = value ? 1 : 0 if [ true, false ].include?(value)
        raise ArgumentError, "#{name} is not a count or a word" unless value.is_a?(Integer) || value.is_a?(String)

        "#{name}=#{value}"
      end
      [ task, mode, *pairs ].compact.join(" ")
    end

    # The integer counts of one or more Results added together, for JobRun (strings and nils dropped).
    def counts(results)
      Array(results).each_with_object(Hash.new(0)) do |result, sum|
        result.to_h.each do |name, value|
          value = value ? 1 : 0 if [ true, false ].include?(value)
          sum[name] += value if value.is_a?(Integer)
        end
      end.symbolize_keys
    end
  end
end
