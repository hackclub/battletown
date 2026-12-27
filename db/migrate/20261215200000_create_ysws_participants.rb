# The list of people a YSWS program itself says took part (Terra first), loaded by staff at /admin/terra from a list the program's team sends. Who counts as
# having done Terra for the milestone bonus (YswsImport::Milestone): a row here whose digest matches the person's sign-in email. It holds a keyed one-way digest
# of each address (YswsParticipant.digest) and nothing else: no readable email anywhere.
class CreateYswsParticipants < ActiveRecord::Migration[8.1]
  def change
    create_table :ysws_participants do |t|
      t.string :ysws, limit: 40, null: false
      t.string :email_digest, limit: 64, null: false # HMAC-SHA256 hex of the normalized email
      t.datetime :created_at, null: false
    end
    add_index :ysws_participants, %i[ysws email_digest], unique: true
    add_check_constraint :ysws_participants, "email_digest ~ '^[0-9a-f]{64}$'", name: "ysws_participants_email_digest_check"
  end
end
