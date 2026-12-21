# Development preview only: with LAPSE_DEMO=1 the made-up demo players (hca_uid "demo-*", see lib/tasks/review_demo.rake) get three fake Lapse recordings that
# play short local WebM clips from public/lapse_demo, so the review page's paint player can be looked at without Lapse, Hackatime or a network. Never loads in
# test or production. Safe to delete.
if Rails.env.development? && ENV["LAPSE_DEMO"] == "1"
  Rails.application.config.to_prepare do
    demo = Module.new do
      def demo_rows = [ [ "demo-lapse-1", "Title screen and menus", 1500 ], [ "demo-lapse-2", "Level one", 2400 ], [ "demo-lapse-3", "Boss sprites", 900 ] ]

      def timelapses(user, **)
        return super unless user&.hca_uid.to_s.start_with?("demo-")

        rows = demo_rows.each_with_index.map do |(id, name, length), index|
          { id: id, name: name, at: (Time.current - (index + 1).days).to_f, duration: 24.0, tracked: length, length: length, url: "#{Lapse::PAGE}/timelapse/#{id}", playback_url: "/lapse_demo/clip-#{index + 1}.webm" }
        end
        Lapse::Result.new(rows, true)
      end

      def playback_url(user, timelapse_id, **)
        return super unless user&.hca_uid.to_s.start_with?("demo-")

        index = demo_rows.index { |row| row[0] == timelapse_id.to_s }
        "/lapse_demo/clip-#{index + 1}.webm" if index
      end
    end
    Lapse.singleton_class.prepend(demo) unless Lapse.singleton_class.ancestors.include?(demo)
  end
end
