# Operator tools for the weekly boss (app/services/bosses/**).
namespace :bosses do
  desc "Create the four launch bosses (Friday 2026-11-13 onwards) if they are missing; never changes an existing boss"
  task seed: :environment do
    puts "bosses:seed created=#{Bosses::Seed.call} total=#{Boss.count}"
  end

  desc "Spawn the next queued boss if the last one is defeated and nobody took over yet (safe to repeat; the hourly hackatime:sync does it too)"
  task fill_vacancy: :environment do
    boss = Bosses::Spawn.fill_vacancy
    if boss
      Bosses::Live.spawned(boss)
      Bosses::Live.flush_pending # this process ends now: let the cable adapter send what it has queued
    end
    puts "bosses:fill_vacancy spawned=#{boss ? 1 : 0}"
  end
end
