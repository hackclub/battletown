# Fake ships of a YSWS program for tests (YswsImport::Fake.directory, keyed by program and email), set back after each test. Included where needed.
module YswsImportHelper
  def self.included(base)
    base.setup { YswsImport::Fake.reset!; Flipper.enable(:terra_path) } # the Terra path is dark by default: these tests exercise it lit (test/integration/terra_path_off_test.rb covers it dark)
    base.teardown { YswsImport::Fake.reset! }
  end

  def ysws_ship(id, title: "Pixel Garden", code_url: "https://github.com/mira-k/pixel-garden", playable_url: "https://pixel.example.com", day: Date.new(2026, 11, 20), picture: false)
    YswsImport::Ship.new(record_id: id, title: title, description: "A small game about flowers.", code_url: code_url, playable_url: playable_url,
                         screenshot_url: (picture ? "fake:0" : nil), approved_on: day, hours: 5)
  end
  alias_method :crescent_ship, :ysws_ship
  alias_method :terra_ship, :ysws_ship

  # The ships the fake source finds for an email in one program.
  def ysws_ships_for(program, email, *ships)
    YswsImport::Fake.directory = (YswsImport::Fake.directory || {}).merge([ program.to_s, email ] => ships)
  end

  def crescent_ships_for(email, *ships) = ysws_ships_for("crescent", email, *ships)

  def terra_ships_for(email, *ships) = ysws_ships_for("terra", email, *ships)

  def crescent = YswsImport::Program.find("crescent")

  def terra = YswsImport::Program.lookup("terra")
end
