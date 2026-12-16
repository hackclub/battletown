# Operator tools for the boss chain (app/services/bosses/**). Each prints one line of counts and boss names only, never a person.
namespace :bosses do
  desc "Seed the boss names and the next-boss settings once, and the first boss when there is none; never changes anything staff edited (safe to repeat)"
  task seed: :environment do
    result = Bosses::Seed.call
    puts "bosses:seed names_added=#{result.names_added} boss_spawned=#{result.boss ? 1 : 0} total=#{Boss.count}"
  end

  desc "Heal the chain: start it when there is no boss, spawn after a boss that ended, record a defeat nobody recorded (safe to repeat; the hourly hackatime:sync does it too)"
  task ensure_live: :environment do
    boss = Bosses::Spawn.ensure_live
    if boss
      Bosses::Live.spawned(boss)
      Bosses::Live.flush_pending # this process ends now: let the cable adapter send what it has queued
    end
    puts "bosses:ensure_live spawned=#{boss ? 1 : 0}"
    released = Coins::Hold.reconcile # a defeat this run recorded frees its held coins (a job queued here would die with the process)
    puts "bosses:ensure_live coin_holds_released=#{released}" if released.positive?
  end

  desc "Deprecated name of bosses:ensure_live (kept for one release, then removed)"
  task fill_vacancy: :environment do
    warn "bosses:fill_vacancy is now bosses:ensure_live"
    Rake::Task["bosses:ensure_live"].invoke
  end

  desc "Release 1 of the boss chain, once, after it is fully rolled out: backfill ships and merch claims, hand over the legacy boss, start the chain (safe to repeat)"
  task cutover: :environment do
    result = Bosses::Cutover.call
    boss = result.boss
    if boss
      Bosses::Live.spawned(boss)
      Bosses::Live.flush_pending
    end
    released = Coins::Hold.reconcile # a boss handed over without a defeat frees its held coins (a job queued here would die with the process)
    puts "bosses:cutover coin_holds_released=#{released}" if released.positive?
    puts "bosses:cutover ships_backfilled=#{result.ships_backfilled} claims_backfilled=#{result.claims_backfilled} claims_conflicting=#{result.claims_conflicting} " \
         "handed_over=#{result.handed_over ? 1 : 0} boss_id=#{boss&.id} boss_number=#{boss&.number} boss_name=#{boss&.name}"
  end
end
