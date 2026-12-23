class AddErrorReasonToJobRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :job_runs, :error_reason, :string, limit: 80
  end
end
