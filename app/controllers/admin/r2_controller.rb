module Admin
  # Image storage in R2 (the plan: projects/battletown/plans/r2-image-storage.md), read-only: whether R2 is set up, what the flag says, how many pictures
  # each table keeps in R2 and in Postgres, what is waiting to be deleted, and the last runs of the maintenance tasks. Counts and state words only
  # (ImageStore::Stats): never an object key, an id, the bucket, the account or the endpoint. There is no staff write here, so nothing to audit; the
  # operator tasks (r2:backfill, r2:sweep ...) run from the command line. If a button is ever added it must write an AdminAudit row.
  class R2Controller < BaseController
    def show
      @snapshot = ImageStore::Stats.snapshot
    end
  end
end
