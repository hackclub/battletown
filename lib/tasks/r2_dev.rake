# Development only: a local stand-in for R2 so the whole image path (upload, serve, backfill, delete, sweep) can be tried in a browser without a
# bucket or a credential. It is the same loopback S3 stub the tests use (test/support/fake_r2.rb), never anything real.
#
#   bin/rails r2:dev_stub                      # prints the environment to start the app with, then serves until Ctrl-C
#   R2_STUB_PORT=4199 R2_STUB_DIR=tmp/r2_dev_stub bin/rails r2:dev_stub
#
# then start the app with what it printed (R2_BUCKET, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, R2_ENDPOINT=http://127.0.0.1:<port>) and turn the
# Flipper flag `r2_storage` on at /admin/flipper. R2_STUB_DIR (optional) keeps the objects across restarts of the stub (written on Ctrl-C/TERM),
# which is what lets you stop it to see "R2 is down", start it again and find the pictures still there. The values below are made up.
namespace :r2 do
  desc "Development only. Serve a local S3-compatible stub on loopback for the R2 settings (R2_STUB_PORT, R2_STUB_DIR); prints the environment to use"
  task dev_stub: :environment do
    abort "r2:dev_stub is for development only." unless Rails.env.development?

    require Rails.root.join("test/support/fake_r2")
    bucket = "dev-bucket"
    key_id = "DEVKEYID0123456789"
    secret = "dev-secret-not-real"
    store = ENV["R2_STUB_DIR"].presence && Rails.root.join(ENV["R2_STUB_DIR"], "objects.bin")

    stub = FakeR2.new(bucket: bucket, key_id: key_id, port: ENV["R2_STUB_PORT"].presence&.to_i || 0)
    if store&.exist?
      Marshal.load(store.binread).each { |key, object| stub.put_directly(key, object[:body], last_modified: object[:last_modified], content_type: object[:content_type], metadata: object[:metadata]) } # rubocop:disable Security/MarshalLoad
    end

    puts "r2:dev_stub listening on #{stub.url} objects=#{stub.keys.size}"
    puts "R2_BUCKET=#{bucket} R2_ACCESS_KEY_ID=#{key_id} R2_SECRET_ACCESS_KEY=#{secret} R2_ENDPOINT=#{stub.url}"
    $stdout.flush

    stopping = Queue.new
    %w[INT TERM].each { |signal| trap(signal) { stopping << true } }
    stopping.pop
    if store
      store.dirname.mkpath
      store.binwrite(Marshal.dump(stub.objects))
    end
    stub.stop
    puts "r2:dev_stub stopped objects=#{stub.keys.size}"
  end
end
