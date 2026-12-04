module QuestTierHelper
  # The difficulty pill, always words ("Hard · +45%"), never color alone. Styles: quests.css (.quest-tier).
  def quest_tier_pill(quest)
    tag.span(quest.difficulty_label, class: "quest-tier quest-tier--#{quest.difficulty}")
  end

  # "15%, 30% or 45%": what the tiers pay, for the lead lines.
  def quest_percents_text(config = Quests::Config.current)
    percents = config.difficulties.values.map { |percent| "#{percent}%" }
    percents.size > 1 ? "#{percents[0..-2].join(', ')} or #{percents.last}" : percents.first.to_s
  end
end
