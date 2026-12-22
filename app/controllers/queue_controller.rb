# The public review queue: how long ships take to get reviewed, as aggregates only (Ships::ReviewStats). No login. The page is one of five
# styles, picked with ?style=1..5 while the look is being chosen; each is queue/styles/_style_<n>.html.erb.
class QueueController < ApplicationController
  STYLES = (1..5).to_a.freeze

  def show
    @stats = Ships::ReviewStats.snapshot
    @style = STYLES.include?(params[:style].to_i) ? params[:style].to_i : STYLES.first
    @switcher = params.key?(:style) || Rails.env.development?
  end
end
