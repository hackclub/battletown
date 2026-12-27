module QuestTierHelper
  # The difficulty pill, always words ("Hard · +15%"), never color alone. A badge variant: theme/badge.css.
  def quest_tier_pill(quest)
    tag.span(quest.difficulty_label, class: "badge", data: { variant: "tier-#{quest.difficulty}" })
  end

  # "5%, 10% or 15%": what the tiers pay, for the lead lines.
  def quest_percents_text(config = Quests::Config.current)
    percents = config.difficulties.values.map { |percent| "#{percent}%" }
    percents.size > 1 ? "#{percents[0..-2].join(', ')} or #{percents.last}" : percents.first.to_s
  end
end
