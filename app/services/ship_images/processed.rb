module ShipImages
  # What is kept of an upload: the re-encoded WebP and its facts. Nothing of the original survives. `thumb` is the small rendition (Processor.thumbnail),
  # present only when the caller asked for one (ship screenshots do); every other caller leaves it nil.
  Processed = Data.define(:content, :width, :height, :byte_size, :sha256, :thumb) do
    def initialize(thumb: nil, **fields) = super(thumb: thumb, **fields)
  end
end
