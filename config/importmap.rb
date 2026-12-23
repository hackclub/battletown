# Pin npm packages by running ./bin/importmap

pin "application"
pin "@hotwired/turbo-rails", to: "turbo.min.js"
pin "@hotwired/stimulus", to: "stimulus.min.js"
pin "@hotwired/stimulus-loading", to: "stimulus-loading.js"
pin_all_from "app/javascript/controllers", under: "controllers"
# Basecoat 1.3.0 (MIT, vendor/basecoat/VERSION), loaded on every page through basecoat_loader (imported by application.js), which
# gates it by kind and re-starts it after a Turbo visit.
pin "basecoat_loader"
pin "basecoat"
# SortableJS 1.15.7 (MIT, vendor/javascript/sortablejs-VERSION): drag-to-reorder with animation for the ship screenshots (controllers/shot_sort_controller).
pin "sortablejs"
