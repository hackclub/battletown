# Fake Crescent ships for tests (YswsImport::Fake.directory), set back after each test. Included where needed.
module YswsImportHelper
  def self.included(base)
    base.setup { YswsImport::Fake.reset! }
    base.teardown { YswsImport::Fake.reset! }
  end

  def crescent_ship(id, title: "Pixel Garden", code_url: "https://github.com/mira-k/pixel-garden", playable_url: "https://pixel.example.com", day: Date.new(2026, 11, 20), picture: false)
    YswsImport::Ship.new(record_id: id, title: title, description: "A small game about flowers.", code_url: code_url, playable_url: playable_url,
                         screenshot_url: (picture ? "fake:0" : nil), approved_on: day, hours: 5)
  end

  def crescent_ships_for(email, *ships)
    YswsImport::Fake.directory = (YswsImport::Fake.directory || {}).merge(email => ships)
  end

  def crescent = YswsImport::Program.find("crescent")
end
