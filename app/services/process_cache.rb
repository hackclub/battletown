# A small cache in this process's memory, for values that cost a database (or R2) round trip on every request although they never change for
# a given key. Rails.cache is Solid Cache in production, so a hit there is itself a query; a hit here is free.
#
#   ProcessCache.fetch("shop_item_image/v1/#{sha256}") { bytes }   # the same for everyone, never stale (the key names the content)
#
# Only for what is safe to keep per process: values that are the same for everyone (or a fact about the server, never personal data served to
# someone else), that nothing ever has to delete from every process at once, and whose key changes when the value does. Version the keys
# (`/v1/`) so a deploy that changes a value's shape never reads an old one. Bounded (least recently used goes first) and empty after a restart.
# Tests get a null store, like Rails.cache, so no test sees another's values.
module ProcessCache
  SIZE = 24.megabytes

  module_function

  def fetch(key, **options, &block) = store.fetch(key, **options, &block)
  def exist?(key) = store.exist?(key)
  def write(key, value, **options) = store.write(key, value, **options)

  def store
    @store ||= Rails.env.test? ? ActiveSupport::Cache::NullStore.new : ActiveSupport::Cache::MemoryStore.new(size: SIZE)
  end

  # Tests that check what a warm cache saves swap in a real store for a while.
  def use(store)
    previous, @store = @store, store
    yield
  ensure
    @store = previous
  end
end
