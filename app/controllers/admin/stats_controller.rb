module Admin
  # The numbers the external stats page reads: JSON only, aggregates only (StatsJson). Staff session like every admin page.
  class StatsController < BaseController
    def show
      render json: StatsJson.new.as_json
    end
  end
end
