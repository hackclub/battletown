require_relative "bosses_helper"

# Shared setup for the event simulator tests: a live boss, and the database counted as local whatever the
# machine's own settings say (CI may reach Postgres by a host name).
module DevSimulatorTestSupport
  include BossesHelper

  def local_database!
    @original_host = DevSimulator.method(:effective_host)
    @original_hostaddr = DevSimulator.method(:effective_hostaddr)
    @original_service = DevSimulator.method(:effective_service)
    DevSimulator.define_singleton_method(:effective_host) { nil }
    DevSimulator.define_singleton_method(:effective_hostaddr) { nil }
    DevSimulator.define_singleton_method(:effective_service) { nil }
  end

  def restore_database_host!
    DevSimulator.define_singleton_method(:effective_host, @original_host) if @original_host
    DevSimulator.define_singleton_method(:effective_hostaddr, @original_hostaddr) if @original_hostaddr
    DevSimulator.define_singleton_method(:effective_service, @original_service) if @original_service
  end

  # The date a ship made now lands on (UTC).
  def utc_today = Time.current.utc.to_date

  # The live boss, spawned a week ago so everything the simulator does happens while it is alive.
  def make_current_boss(hp: 500, hp_per_hour_milli: 10_000)
    make_boss(hp: hp, hp_per_hour_milli: hp_per_hour_milli, spawned_at: Time.current - 7.days)
  end
end
